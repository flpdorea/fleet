#!/usr/bin/env bash
# The part of the merge check a script can decide. It reads everything live
# from GitHub, so run it with --merge only once the reviewer has answered.
#
#   merge-gate.sh [--low-risk] [--merge] <owner/repo> <pr>:<sha>...
#
# List a stack bottom to top, all of it. <sha> is the full commit the reviewer
# passed. --low-risk says the reviewer called every pull request low-risk.
# Without --merge it only checks. Exits 0 when it may merge (or merged), 1 with
# "OWNER: <reason>" when the owner has to, 2 on a usage error.
set -euo pipefail

owner() { echo "OWNER: $*"; exit 1; }
usage() { echo "usage: merge-gate.sh [--low-risk] [--merge] <owner/repo> <pr>:<sha>..." >&2; exit 2; }
trap 'echo "OWNER: could not verify (line $LINENO)"; exit 1' ERR

low_risk=false merge=false
while [ $# -gt 0 ]; do
  case $1 in
    --low-risk) low_risk=true ;;
    --merge) merge=true ;;
    -*) usage ;;
    *) break ;;
  esac
  shift
done
[ $# -ge 2 ] || usage
repo=$1
shift
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
numbers=()
for arg in "$@"; do
  [[ $arg =~ ^[0-9]+:[0-9a-f]{40}$ ]] || usage
  numbers+=("${arg%%:*}")
done
wanted=$(IFS=,; echo "${numbers[*]}")

# Paths only the owner merges: the crew's own rules, agents' instructions and
# hooks, and CI.
owned='(^|/)(\.orca|\.github|\.claude|\.agents|\.codex|\.cursor|\.husky)/|(^|/)(CLAUDE|AGENTS|CLAUDE\.local)\.md$|(^|/)(\.mcp\.json|orca\.yaml|CODEOWNERS|\.gitlab-ci\.yml)$|(^|/)\.env'

# The level is the one on the default branch, never a checkout's.
level=$(gh api -H 'Accept: application/vnd.github.raw' "repos/$repo/contents/.orca/crew.json" 2>/dev/null | jq -r '.merge // empty' 2>/dev/null) || level=
case $level in
  all) ;;
  low-risk) $low_risk || owner "the crew merges only low-risk changes, and the reviewer did not call this one low-risk" ;;
  *) owner "the merge level is '${level:-missing}'" ;;
esac

# A stack merges whole or not at all.
stacked=$(gh api --paginate "repos/$repo/stacks?per_page=100" |
  jq -rs --argjson pr "${numbers[0]}" '[.[][] | select(.open)
    | select(any(.pull_requests[]; .number == $pr))][0]
    | if . == null then "" else [.pull_requests[] | select(.state == "open") | .number] | map(tostring) | join(",") end')
[ "${stacked:-${numbers[0]}}" = "$wanted" ] || owner "this is not the whole stack, which is ${stacked:-not a stack}"

# shellcheck disable=SC2016 # GraphQL variables, not the shell's
query='query($owner:String!,$name:String!,$n:Int!){repository(owner:$owner,name:$name){
  defaultBranchRef{name} mergeQueue{id} viewerDefaultMergeMethod
  pullRequest(number:$n){state isDraft isCrossRepository baseRefName headRefName headRefOid changedFiles
    mergeStateStatus reviewDecision autoMergeRequest{enabledAt}
    reviewThreads(first:100){totalCount nodes{isResolved}}
    timelineItems(last:1,itemTypes:[READY_FOR_REVIEW_EVENT]){nodes{... on ReadyForReviewEvent{createdAt}}}
    commits(last:1){nodes{commit{oid statusCheckRollup{contexts(first:100){totalCount nodes{
      ... on CheckRun{status conclusion} ... on StatusContext{state}}}}}}}}}}'

base=
for arg in "$@"; do
  n=${arg%%:*} sha=${arg#*:}
  data=$(gh api graphql -f owner="${repo%%/*}" -f name="${repo#*/}" -F n="$n" -f query="$query" | jq -c .data.repository)
  default=$(jq -r .defaultBranchRef.name <<<"$data")
  method=$(jq -r '.viewerDefaultMergeMethod | ascii_downcase' <<<"$data")
  reason=$(jq -r --arg sha "$sha" --arg base "${base:-$default}" '
    .mergeQueue as $queue | .pullRequest as $p
    | ($p.commits.nodes[0].commit) as $c | ($c.statusCheckRollup.contexts) as $checks
    | if $queue != null then "the branch has a merge queue"
      elif $p.state != "OPEN" then "it is \($p.state)"
      elif $p.isDraft then "it is a draft"
      elif $p.isCrossRepository then "it comes from a fork"
      elif $p.baseRefName != $base then "it targets \($p.baseRefName), not \($base)"
      elif $p.headRefOid != $sha or $c.oid != $sha then "its commit is not the one reviewed"
      elif $p.autoMergeRequest != null then "auto-merge is on"
      elif ($p.reviewDecision // "APPROVED") != "APPROVED" then "its review decision is \($p.reviewDecision)"
      elif $p.reviewThreads.totalCount > 100 or any($p.reviewThreads.nodes[]; .isResolved | not) then "it has open review threads"
      elif any($p.timelineItems.nodes[]; (.createdAt | fromdate) > now - 180) then "it was marked ready under three minutes ago, so checks may still start"
      elif $checks == null or $checks.totalCount > 100 then "its checks are missing or too many to read"
      elif any($checks.nodes[]; (.conclusion // .state // "PENDING") as $r | ["SUCCESS","SKIPPED","NEUTRAL"] | index($r) | not) then "a check has not passed"
      elif all($checks.nodes[]; (.conclusion // .state) != "SUCCESS") then "no check ran"
      elif $p.mergeStateStatus != "CLEAN" then "GitHub calls its merge state \($p.mergeStateStatus)"
      else "" end' <<<"$data")
  [ -z "$reason" ] || owner "#$n: $reason"

  # Both names of a renamed file count. GitHub lists 3000 files at most.
  files=$(gh api --paginate "repos/$repo/pulls/$n/files?per_page=100" | jq -cs 'add // []')
  [ "$(jq length <<<"$files")" = "$(jq .pullRequest.changedFiles <<<"$data")" ] || owner "#$n: could not list every file it changes"
  hit=$(jq -r --arg re "$owned" '[.[] | .filename, (.previous_filename // empty) | select(test($re; "i"))][0] // ""' <<<"$files")
  [ -z "$hit" ] || owner "#$n changes $hit, which only the owner merges"
  base=$(jq -r .pullRequest.headRefName <<<"$data")
done

if ! $merge; then
  echo "OK: may merge at level $level"
  exit 0
fi
if [ $# = 1 ]; then
  # GitHub refuses if the head moved from the reviewed commit.
  gh pr merge "$n" --repo "$repo" "--$method" --match-head-commit "$sha" || owner "GitHub refused the merge"
else
  # gh stack merge cannot pin commits, so compare afterwards too.
  top=${numbers[-1]}
  GH_REPO=$repo gh stack merge "$top" --yes "--$method" || owner "GitHub refused the stack's merge"
fi
for arg in "$@"; do
  state=$(gh pr view "${arg%%:*}" --repo "$repo" --json state,headRefOid -q '.state + " " + .headRefOid')
  [ "$state" = "MERGED ${arg#*:}" ] || owner "after merging, #${arg%%:*} is '$state', not the reviewed commit: check it now"
done
echo "MERGED: $wanted"
