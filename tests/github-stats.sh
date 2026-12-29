#!/usr/bin/env bash
# Runs nix/github-stats.sh against a fake gh and a fake curl, without GitHub
# or a collector.
#
#   tests/github-stats.sh
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/nix/github-stats.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work/home FAKE=$work/fake FLEET_CONTEXT=me FLEET_OTLP_ENDPOINT=http://collector
crews=$HOME/.config/fleet/crews
mkdir -p "$HOME" "$FAKE" "$work/bin"

cat >"$work/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls"
filter=
for ((i = 1; i <= $#; i++)); do [ "${!i}" != --jq ] || { j=$((i + 1)); filter=${!j}; }; done
case "$*" in
  *name=broken*) exit 1 ;;
  *graphql*) jq -c "$filter" "$FAKE/pulls" ;;
  *actions/workflows/1/runs*) jq -c "$filter" "$FAKE/runs" ;;
  *actions/workflows/*/runs*) exit 1 ;;
  *actions/workflows*) jq -r "$filter" "$FAKE/workflows" ;;
  *dependabot/alerts*) echo '{"message":"Forbidden"}'; exit 1 ;;
  *secret-scanning/alerts*) echo 1; echo 2 ;;
  *) exit 1 ;;
esac
GH
cat >"$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
[ ! -e "$FAKE/down" ] || exit 7
echo "$*" >"$FAKE/sent"
CURL
chmod +x "$work/bin/gh" "$work/bin/curl"
export PATH=$work/bin:$PATH

failed=0 count=0
run() { bash -euo pipefail "$script" "$@"; }
# is <metric> <labels, sorted, joined with a space> <value>, in the last dry run
is() {
  local got
  count=$((count + 1))
  got=$(jq -r --arg n "fleet.$1" --arg l "$2" '.resourceMetrics[0].scopeMetrics[0].metrics[] | select(.name == $n)
    | .gauge.dataPoints[] | select(([.attributes[].value.stringValue] | sort | join(" ")) == $l) | .asDouble | . * 100 | round / 100' <<<"$out")
  [ "$got" = "$3" ] || { echo "case $count: $1 of $2 is '$got', expected '$3'"; failed=1; }
}
check() { count=$((count + 1)); "$@" || { echo "case $count failed: $*"; failed=1; }; }
crew() { mkdir -p "$crews/$1"; echo "$2" >"$crews/$1/crew.json"; }

# No crew, nothing asked and nothing sent.
run
check test ! -e "$FAKE/calls"
check test ! -e "$FAKE/sent"

jq -n 'def ago(h): now - h * 3600 | todate;
  {data: {repository: {defaultBranchRef: {name: "main"}, total: {totalCount: 7},
    merged: {nodes: [
      {title: "fix: a", createdAt: ago(10), mergedAt: ago(9)},
      {title: "Revert \"b\"", createdAt: ago(10), mergedAt: ago(7)},
      {title: "fixture: c", createdAt: ago(10), mergedAt: ago(5)},
      {title: "feat: d", createdAt: ago(10), mergedAt: ago(3)},
      {title: "fix: old", createdAt: ago(2000), mergedAt: ago(1000)}]},
    open: {nodes: [
      {isDraft: false, createdAt: ago(9), updatedAt: ago(1), timelineItems: {nodes: [{createdAt: ago(2)}]}},
      {isDraft: false, createdAt: ago(5), updatedAt: ago(1), timelineItems: {nodes: []}},
      {isDraft: true, createdAt: ago(99), updatedAt: ago(4), timelineItems: {nodes: []}}]}}}}' >"$FAKE/pulls"
jq -n '{workflow_runs: [
  {name: "ci", event: "push", conclusion: "failure", created_at: "2026-01-02T00:00:00Z"},
  {name: "ci", event: "push", conclusion: "success", created_at: "2026-01-01T00:00:00Z"},
  {name: "ci", event: "push", conclusion: "cancelled", created_at: "2026-01-03T00:00:00Z"},
  {name: "ci", event: "pull_request", conclusion: "failure", created_at: "2026-01-04T00:00:00Z"},
  {name: "ci", event: "push", conclusion: "skipped", created_at: "2026-01-05T00:00:00Z"}]}' >"$FAKE/runs"
echo '{"workflows":[{"id":1,"state":"active","path":".github/workflows/ci.yml"},{"id":2,"state":"active","path":"dynamic/dependabot/updates"},{"id":3,"state":"disabled_manually","path":".github/workflows/old.yml"}]}' >"$FAKE/workflows"
crew o/app '{"repo":"o/app"}'
crew o/broken '{"repo":"o/broken","bots":[{"role":"lead","name":"Broken Lead"}]}'
crew o/bad '{"repo":'
crew o/odd '{"repo":"o/odd","bots":"x"}'
crew o/evil '{"repo":"o/app/../../user"}'
out=$(run --dry-run 2>"$work/err")
is github.up "app o" 1
is github.up "broken o" 0
is crew.bot "Broken Lead broken lead o" 1
is github.pulls.merged "app o" 7
is github.pulls.merge_time "app o" 14400
is github.pulls.fixes "app o" 0.5
is github.workflow.passed "app ci o" 0.5
is github.workflow.last "app ci o" 0
is github.alerts.open "app o secret-scanning" 3
is github.alerts.open "app dependabot o" ""
hours() { jq -r --arg n "fleet.github.$1" '.resourceMetrics[0].scopeMetrics[0].metrics[] | select(.name == $n) | .gauge.dataPoints[0].asDouble / 3600 | round' <<<"$out"; }
check test "$(hours pulls.ready_age)" = 5
check test "$(hours pulls.draft_idle)" = 4
check grep -q "could not read o/broken" "$work/err"
check test "$(grep -c 'o/evil\|\.\./' "$FAKE/calls")" = 0
check test "$(grep -c 'workflows/[23]/runs' "$FAKE/calls")" = 0
is github.up "o odd" 1
check test ! -e "$FAKE/sent"
# It only reads: no call names a method or sends a field besides the query's.
check test "$(grep -cE -- '-X|--method|mutation' "$FAKE/calls")" = 0

run 2>/dev/null
check grep -q 'http://collector/v1/metrics' "$FAKE/sent"
# With nothing open or merged, waiting is zero and the median is missing.
jq '.data.repository |= (.merged.nodes = [] | .open.nodes = [])' "$FAKE/pulls" >"$work/p" && mv "$work/p" "$FAKE/pulls"
out=$(run --dry-run 2>/dev/null)
is github.pulls.ready_age "app o" 0
is github.pulls.merge_time "app o" ""
# A collector that is down is said, not fatal.
touch "$FAKE/down"
check grep -q "could not send" <(run 2>&1)

[ "$failed" = 0 ] || exit 1
echo "github-stats: $count cases passed"
