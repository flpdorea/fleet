# fleet-github-stats - sends how the crews' repositories do on GitHub to the
# collector, for the Goals dashboard.
#
# Every 15 minutes, for each repository with a crew in this context
# (~/.config/fleet/crews/<owner>/<repo>/crew.json), with the login `gh`
# already has. It only reads. The gauges:
#
#   fleet.github.up                1 when the repository could be read
#   fleet.github.pulls.merged      pull requests merged so far, bots' included
#   fleet.github.pulls.merge_time  median time from opened to merged, of the
#                                  last 100 merged within 30 days (seconds)
#   fleet.github.pulls.fixes       share of those that are a fix or a revert,
#                                  by title
#   fleet.github.pulls.ready_age   how long the oldest pull request that is
#                                  ready for review has been (seconds)
#   fleet.github.pulls.draft_idle  how long the most neglected draft has been
#                                  untouched (seconds)
#   fleet.github.workflow.passed   share of each workflow's last 100 runs on the
#                                  default branch that passed
#   fleet.github.workflow.last     1 when its last run there passed
#   fleet.github.alerts.open       open alerts, by kind; missing when they are
#                                  off or this login may not read them
#
#   fleet.crew.bot                 1 for each bot of the crew plan, with its role;
#                                  sent even when GitHub can't be read
#
# labelled with the repository the way Claude Code's metrics are
# (vcs.owner.name, vcs.repository.name), and fleet.context on the resource.
# Packaged by the Nix module with writeShellApplication; needs
# FLEET_CONTEXT and FLEET_OTLP_ENDPOINT. With --dry-run, prints the message
# instead of sending it.

dry_run=false
[ "${1:-}" = "--dry-run" ] && dry_run=true

repos=() bots='[]'
for plan in "$HOME"/.config/fleet/crews/*/*/crew.json; do
  repo=$(jq -er '.repo | strings' "$plan" 2>/dev/null) || continue
  [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || continue
  repos+=("$repo")
  # A plan edited by hand into something else loses its bots, not the rest.
  bots=$(jq -c --argjson bots "$bots" --arg repo "$repo" \
    '$bots + [(.bots | arrays)[] | objects | select((.name | strings) and (.role | strings)) | {repo: $repo, name, role}]' "$plan")
done
[ ${#repos[@]} -gt 0 ] || exit 0

# shellcheck disable=SC2016 # GraphQL's own variables
query='query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    total: pullRequests(states: MERGED) { totalCount }
    merged: pullRequests(states: MERGED, first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) {
      nodes { title createdAt mergedAt }
    }
    open: pullRequests(states: OPEN, first: 100, orderBy: {field: CREATED_AT, direction: ASC}) {
      nodes { isDraft createdAt updatedAt
        timelineItems(itemTypes: READY_FOR_REVIEW_EVENT, last: 1) { nodes { ... on ReadyForReviewEvent { createdAt } } } }
    }
  }
}'

# One repository's figures, as a list of {name, unit, value, labels}.
read_repo() { # <owner/name>
  local repo=$1 pulls branch workflows id runs='[]' one alerts='[]' kind count
  pulls=$(gh api graphql -f query="$query" -f owner="${repo%%/*}" -f name="${repo#*/}" --jq '.data.repository') || return 1
  branch=$(jq -er '.defaultBranchRef.name | @uri' <<<"$pulls") || return 1
  # GitHub's own workflows, such as Dependabot's, have a path under dynamic/.
  workflows=$(gh api "repos/$repo/actions/workflows?per_page=100" \
    --jq '.workflows[] | select(.state == "active" and (.path | startswith("dynamic/") | not)) | .id') || return 1
  for id in $workflows; do
    one=$(gh api "repos/$repo/actions/workflows/$id/runs?branch=$branch&status=completed&per_page=100" \
      --jq '[.workflow_runs[] | select(.event != "pull_request" and (.conclusion | IN("success", "failure", "timed_out", "startup_failure"))) | {name, at: .created_at, ok: (.conclusion == "success")}]') || return 1
    runs=$(jq -c --argjson one "$one" '. + $one' <<<"$runs")
  done
  for kind in dependabot secret-scanning; do
    count=$(gh api --paginate "repos/$repo/$kind/alerts?state=open&per_page=100" --jq length 2>/dev/null | jq -s 'add // 0') || continue
    alerts=$(jq -c --arg kind "$kind" --argjson n "$count" '. + [{kind: $kind, n: $n}]' <<<"$alerts")
  done
  jq -nc --argjson pulls "$pulls" --argjson runs "$runs" --argjson alerts "$alerts" '
    def f(name; unit; value; labels): {name: "github.\(name)", unit: unit, value: value, labels: labels};
    def median: sort | if length % 2 == 1 then .[length / 2 | floor] else (.[length / 2] + .[length / 2 - 1]) / 2 end;
    ([$pulls.merged.nodes[] | select((.mergedAt | fromdate) > now - 30 * 86400)]) as $merged
    | [
      f("pulls.merged"; ""; $pulls.total.totalCount; {}),
      (if $merged == [] then empty else
        f("pulls.merge_time"; "s"; [$merged[] | (.mergedAt | fromdate) - (.createdAt | fromdate)] | median; {}),
        f("pulls.fixes"; "1"; ([$merged[] | select(.title | test("^(fix|revert)\\b"; "i"))] | length) / ($merged | length); {})
      end),
      f("pulls.ready_age"; "s"; [$pulls.open.nodes[] | select(.isDraft | not) | now - ((.timelineItems.nodes[0].createdAt // .createdAt) | fromdate)] | max // 0; {}),
      f("pulls.draft_idle"; "s"; [$pulls.open.nodes[] | select(.isDraft) | now - (.updatedAt | fromdate)] | max // 0; {}),
      ($runs | group_by(.name)[] | {workflow: .[0].name} as $w
        | f("workflow.passed"; "1"; (map(select(.ok)) | length) / length; $w),
          f("workflow.last"; ""; (if max_by(.at).ok then 1 else 0 end); $w)),
      ($alerts[] | f("alerts.open"; ""; .n; {kind: .kind}))
    ]'
}

all='[]'
for repo in "${repos[@]}"; do
  if figures=$(read_repo "$repo"); then up=1; else
    up=0 figures='[]'
    echo "could not read $repo; is gh signed in, and may it read the repository?" >&2
  fi
  all=$(jq -c --argjson bots "$bots" --arg repo "$repo" --arg owner "${repo%%/*}" --arg name "${repo#*/}" --argjson up "$up" --argjson figures "$figures" '
    . + ($figures + [{name: "github.up", unit: "", value: $up, labels: {}}]
        + [$bots[] | select(.repo == $repo) | {name: "crew.bot", unit: "", value: 1, labels: {bot: .name, role: .role}}]
      | map(.labels += {"vcs.owner.name": $owner, "vcs.repository.name": $name}))' <<<"$all")
done

payload=$(jq -c --arg ctx "$FLEET_CONTEXT" --arg now "$(date +%s%N)" '
  def attr(k; v): {key: k, value: {stringValue: v}};
  {resourceMetrics: [{
    resource: {attributes: [attr("service.name"; "fleet-github-stats"), attr("fleet.context"; $ctx)]},
    scopeMetrics: [{scope: {name: "fleet"}, metrics: [group_by(.name)[] | {
      name: "fleet.\(.[0].name)", unit: .[0].unit,
      gauge: {dataPoints: map({asDouble: .value, timeUnixNano: $now, attributes: [.labels | to_entries[] | attr(.key; .value)]})}}]}]
  }]}' <<<"$all")

if $dry_run; then
  jq . <<<"$payload"
else
  curl -fsS --max-time 10 -X POST "$FLEET_OTLP_ENDPOINT/v1/metrics" \
    -H 'Content-Type: application/json' --data-binary "$payload" >/dev/null \
    || echo "could not send the GitHub figures to $FLEET_OTLP_ENDPOINT" >&2
fi
