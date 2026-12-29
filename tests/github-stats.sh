#!/usr/bin/env bash
# Tests both scripts that send metrics to the collector: nix/github-stats.sh
# against a fake gh, and nix/plan-usage.sh against a fake orca. curl is fake
# too, so nothing reaches GitHub, Orca or a collector.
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

# --- nix/plan-usage.sh ---
# Self-contained: only $work is shared with the part above.
plan=$work/plan plan_script=$(cd "$(dirname "$0")/.." && pwd)/nix/plan-usage.sh
mkdir -p "$plan/bin" "$plan/state"
cat >"$plan/bin/orca" <<'ORCA'
#!/usr/bin/env bash
[ "$*" = "account list --json" ] || { echo "unexpected: orca $*" >&2; exit 64; }
cat "$PLAN/stdout"
cat "$PLAN/stderr" >&2
exit "$(cat "$PLAN/exit")"
ORCA
cat >"$plan/bin/curl" <<'CURL'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" != --data-binary ] || printf '%s\n' "$2" >>"$PLAN/sent"; shift; done
CURL
chmod +x "$plan/bin/orca" "$plan/bin/curl"

plan_failed=0 plan_count=0
# plan_run <exit> <stdout> [stderr]: one run of the timer, as systemd does it.
# Leaves the journal in $plan/journal and the payloads in $plan/sent.
plan_run() {
  printf '%s' "$1" >"$plan/exit"
  printf '%s' "$2" >"$plan/stdout"
  printf '%s' "${3:-}" >"$plan/stderr"
  : >"$plan/sent"
  plan_status=0
  PLAN=$plan PATH=$plan/bin:$PATH RUNTIME_DIRECTORY=$plan/state FLEET_CONTEXT=me FLEET_OTLP_ENDPOINT=http://collector \
    bash -euo pipefail "$plan_script" >"$plan/journal" 2>&1 || plan_status=$?
}
plan_forget() { rm -rf "$plan/state"; mkdir "$plan/state"; }
# plan_logs <what it shows> <expected journal>
plan_logs() {
  plan_count=$((plan_count + 1))
  [ "$(cat "$plan/journal")" = "$2" ] || { echo "plan usage, $1: the journal is '$(cat "$plan/journal")', expected '$2'"; plan_failed=1; }
}

# What Orca 1.4.324 prints when its server is not running.
plan_down='{"id":"local","ok":false,"error":{"code":"runtime_unavailable","message":"Orca closed the connection before responding.","data":{"requestSent":true}},"_meta":{"runtimeId":null}}'
plan_run 1 "$plan_down"
plan_logs "failed command" "orca account list failed (exit 1; is orca-serve-me up?): runtime_unavailable: Orca closed the connection before responding."

# The command works, but Orca could not read a provider's usage. Codex is not
# signed in here, which is no problem to report.
plan_answer() { # <claude's reading> [codex's]
  jq -nc --argjson claude "$1" --argjson codex "${2:-null}" '{id: "1", ok: true, result: {
    claude: {accounts: [], activeAccountId: null, systemDefaultEmail: null}, rateLimits: {claude: $claude,
      codex: ($codex // {provider: "codex", session: null, weekly: null, updatedAt: 1, error: "Codex not signed in", status: "unavailable"}),
      claudeTarget: {runtime: "host", wslDistro: null}, cursorAuthConfigured: false}}, _meta: {runtimeId: "r"}}'
}
plan_window='{"usedPercent":40,"windowMinutes":300,"resetsAt":1767000000000,"resetDescription":"9:20 AM"}'
plan_limited='{"provider":"claude","session":'$plan_window',"weekly":null,"updatedAt":1,"planType":"max_5x","status":"error","error":"Claude usage is rate limited right now.","usageMetadata":{"failureKind":"rate-limited","attemptedSources":["oauth"],"retryAtMs":1766998800000}}'
plan_run 0 "$(plan_answer "$plan_limited")"
plan_logs "provider error" "Orca could not read the claude usage (error, rate-limited, next try after 2025-12-29T09:00:00Z): Claude usage is rate limited right now."

# Nothing private reaches the journal, wherever Orca could put it. All made up.
plan_private='jane|Doe|Acme|example\.org|sk-ant|Zx81|eyJ|secret-project|b7e1c2d4'
# plan_hides <where the private values are> <expected journal>
plan_hides() {
  plan_logs "$1" "$2"
  plan_count=$((plan_count + 1))
  ! grep -qiE "$plan_private" "$plan/journal" || { echo "plan usage, $1: the journal has private text: $(cat "$plan/journal")"; plan_failed=1; }
}
plan_error() { jq -nc --arg message "$1" '{id: "1", ok: false, error: {code: "runtime_error", message: $message, data: {email: "jane.doe@example.org"}}, _meta: {runtimeId: null}}'; }
plan_cli="orca account list failed (exit 1; is orca-serve-me up?)"
plan_run 1 "$(plan_error "No account for jane.doe@example.org at /home/jane/secret-project/.claude.json")"
plan_hides "email and path in the command's error" "$plan_cli: runtime_error: No account for [email] at [path]"
plan_run 1 "$(plan_error 'Sent Bearer Zx81 and api_key=Zx81 and sk-ant-oat01-Zx81 to https://jane:Zx81@example.org/v1?key=Zx81 as @jane')"
plan_hides "tokens in the command's error" "$plan_cli: runtime_error: Sent Bearer [token] and api_key=[token] and [token] to [url] as [account]"
plan_run 1 "$(plan_error 'No Claude account matches "Jane Doe", isn'"'"'t it '"'"'Acme'"'"'? id b7e1c2d4-0000-4000-8000-000000000000')"
plan_hides "quoted names in the command's error" "$plan_cli: runtime_error: No Claude account matches [quoted], isn't it [quoted]? id [token]"
plan_run 1 '{"accounts":[{"email":"jane.doe@example.org"' ''
plan_hides "cut answer" "$plan_cli: no readable error"
plan_run 1 '' $'node:internal/process:1\n  throw jane("error")'"$(printf 'x%.0s' {1..9000})"$'\n\nError: connect ENOENT /home/jane/.config/orca/o.sock\n    at f (/home/jane/a.js:1:2)\n'
plan_hides "stderr alone" "$plan_cli: Error: connect ENOENT [path]"
plan_run 0 '{"ok":false,"result":{"claude":{"accounts":[{"email":"jane.doe@example.org"}]}}}'
plan_hides "ok false without an error" "orca account list answered without a reading: no readable error"
plan_run 0 "$(plan_error "Signed out: jane.doe@example.org")"
plan_hides "ok false" "orca account list answered without a reading: runtime_error: Signed out: [email]"
plan_run 0 '{"ok":true,"result":{"rateLimits":"jane.doe@example.org"}}'
plan_hides "answer of another shape" "orca account list: its answer has another shape than expected"
plan_accounts() { jq -c '.result.claude.accounts = [{id: "b7e1c2d4", email: "jane.doe@example.org", displayName: "Jane Doe", organizationName: "Acme (EU)"}]' <<<"$1"; }
plan_text() { plan_accounts "$(plan_answer "$(jq -c --arg e "$1" '.error = $e | .usageMetadata = {failureKind: "missing-credentials", authProvenance: "managed:jane.doe@example.org", account: {email: "jane.doe@example.org"}}' <<<"$plan_limited")")"; }
plan_run 0 "$(plan_text "System default credentials match jane.doe@example.org. Sign in to System default again.")"
plan_hides "email in the provider's error" "Orca could not read the claude usage (error, missing-credentials): System default credentials match [account]. Sign in to System default again."
plan_run 0 "$(plan_text $'Account JANE  DOE of Acme (EU),\nslot b7e1c2d4, was refused')"
plan_hides "account names in the provider's error" "Orca could not read the claude usage (error, missing-credentials): Account [account] of [account], slot [account], was refused"
plan_run 0 "$(plan_text "Hello Jane, Acme refused jane.doe%40example.org")"
plan_hides "part of an account name" "Orca could not read the claude usage (error, missing-credentials): Hello [account], [account] refused [email]"
# An account can have an empty name: it hides nothing, and the others still count.
plan_unnamed() { jq -c '.result.claude.accounts += [{id: "", email: "", displayName: " ", organizationName: "@"}] | .result.claude.systemDefaultEmail = ""' <<<"$1"; }
plan_run 0 "$(plan_unnamed "$(plan_text "Hello Jane, Acme refused slot b7e1c2d4 twice")")"
plan_hides "empty account name" "Orca could not read the claude usage (error, missing-credentials): Hello [account], [account] refused slot [account] twice"
plan_run 1 "$(plan_error "Authorization: token Zx81 then password Zx81, refresh token is Zx81, SKANTABCDEFGHIJKLMNOP")"
plan_hides "secrets without a sign before them" "$plan_cli: runtime_error: Authorization=[token] then password=[token] refresh token=[token] [token]"
plan_run 1 '{"ok":false,"error":{"code":"runtime_timeout"}}'
plan_logs "error without a message" "$plan_cli: runtime_timeout: no message"
plan_run 1 '{"ok":false,"error":{"code":-32000,"message":"boom"}}'
plan_logs "error without a text code" "$plan_cli: unknown: boom"
plan_run 1 "$(plan_error "$(printf 'ab %.0s' {1..200})")"
plan_logs "long message" "$plan_cli: runtime_error: $(printf 'ab %.0s' {1..100})..."
plan_run 0 "$(plan_accounts "$(plan_answer '{"status":"error","error":"Claude usage is unavailable.","buckets":[{"name":"Claude","usedPercent":1}]}' '{"status":"error","error":"no network","planType":"plus"}')")"
plan_logs "two providers, and a quota named like one" "Orca could not read the claude usage (error): Claude usage is unavailable.
Orca could not read the codex usage (error): no network"
plan_run 0 '{"ok":true,"result":{}}'
plan_logs "no rate limits" "Orca has no plan usage reading for this context"
plan_run 0 "$(plan_answer '{"provider":"jane.doe@example.org","session":null,"weekly":null,"status":"Jane Doe","error":{"email":"jane.doe@example.org"},"usageMetadata":{"failureKind":"sk-ant-oat01-Zx81"}}')"
plan_hides "private values in fixed fields" "Orca could not read the claude usage (unknown, unknown): no error text"

# An outage of hours stays readable: an error is logged when it starts, when it
# changes and once an hour, and so is its end.
plan_forget
plan_run 1 "$plan_down"
plan_first=$(cat "$plan/journal")
plan_run 1 "$plan_down"
plan_logs "same error a minute later" ""
plan_run 0 "$(plan_answer "$plan_limited")"
plan_logs "another error" "Orca could not read the claude usage (error, rate-limited, next try after 2025-12-29T09:00:00Z): Claude usage is rate limited right now."
plan_run 1 "$plan_down"
plan_logs "the first error again" "$plan_first"
touch -d '61 minutes ago' "$plan/state"/*
plan_run 1 "$plan_down"
plan_logs "same error an hour later" "$plan_first"
plan_ok='{"provider":"claude","session":'$plan_window',"weekly":null,"updatedAt":1,"planType":"max_5x","status":"ok","error":null,"usageMetadata":{}}'
plan_run 0 "$(plan_answer "$plan_ok")"
plan_logs "recovery" "Orca reports the plan usage again"
plan_run 0 "$(plan_answer "$plan_ok")"
plan_logs "healthy, with a provider this context does not use" ""
plan_run 0 "$(plan_unnamed "$(plan_answer "$plan_ok")")"
plan_logs "healthy, with an empty account name" ""

plan_forget
plan_run 0 "$(plan_answer null '{"status":"unavailable","error":"Codex not signed in"}')"
plan_logs "no reading at all" "Orca has no plan usage reading for this context"

# What the collector gets does not depend on what is logged.
# plan_sends <what the case is> <expected points, one per line>
plan_sends() {
  local got
  plan_count=$((plan_count + 1))
  got=$(jq -r '.resourceMetrics[] | ([.resource.attributes[].value.stringValue] | join(" ")) as $from
    | .scopeMetrics[].metrics[] | .name as $name | .gauge.dataPoints[]
    | "\($from) \($name) \([.attributes[].value.stringValue] | join(" ")) \(.asDouble)"' "$plan/sent")
  [ "$plan_status $got" = "0 $2" ] || { echo "plan usage, $1: exit $plan_status, sent '$got', expected '$2'"; plan_failed=1; }
}
plan_of='fleet-plan-usage me fleet.plan'
plan_windows="$plan_of.used claude max_5x session 0.4
$plan_of.resets_at claude max_5x session 1767000000
$plan_of.window claude max_5x session 300
$plan_of.up claude max_5x"
plan_run 0 "$(plan_answer "$plan_ok")"
plan_sends "healthy, with a provider this context does not use" "$plan_windows 1"
plan_run 0 "$(plan_answer "$plan_limited")"
plan_sends "provider error" "$plan_windows 0"
plan_run 0 "$(plan_answer "$(jq -c '.usageMetadata = "x"' <<<"$plan_limited")")"
plan_sends "provider error that cannot be described" "$plan_windows 0"
plan_run 1 "$plan_down"
plan_sends "failed command" "$plan_of.up orca unknown 0"
plan_run 0 "$plan_down"
plan_sends "ok false" "$plan_of.up orca unknown 0"

# Logging never stops the sending, also when the last error cannot be cleared
# or replaced. Root writes anywhere, so there these cases would prove nothing.
plan_forget
plan_run 1 "$plan_down"
chmod 0400 "$plan/state/problem"
chmod 0500 "$plan/state"
if [ -w "$plan/state" ]; then
  echo "plan-usage: skipped the cases for a folder that is not writable, run this as another user than root"
else
  plan_run 0 "$(plan_answer "$plan_ok")"
  plan_sends "healthy, folder not writable" "$plan_windows 1"
  plan_logs "healthy, folder not writable" ""
  plan_run 0 "$(plan_answer "$plan_limited")"
  plan_sends "provider error, folder not writable" "$plan_windows 0"
  plan_run 1 "$plan_down"
  plan_sends "failed command, folder not writable" "$plan_of.up orca unknown 0"
fi
chmod 0700 "$plan/state"

[ "$plan_failed" = 0 ] || exit 1
echo "plan-usage: $plan_count cases passed"
