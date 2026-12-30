#!/usr/bin/env bash
# Runs the reviewer's run-signoff.sh and the lead's merge-gate.sh against a
# fake gh and a local repository, without GitHub, and the efficiency analyst's
# usage.sh against a fake gcx, without Grafana.
#
#   tests/crew-scripts.sh
set -euo pipefail
roles=$(cd "$(dirname "$0")/.." && pwd)/homes/bots/roles
signoff=$roles/reviewer/skills/signoff/run-signoff.sh
gate=$roles/lead/skills/merge-check/merge-gate.sh
usage=$roles/efficiency-analyst/skills/efficiency-report/usage.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work/home XDG_CACHE_HOME=$work/cache GATE_SLEEP=0 SIGNOFF_MIN_FREE_MB=1 FAKE=$work/fake SECRET_TOKEN=leak
export GIT_CONFIG_GLOBAL=$work/gitconfig
crew=$HOME/.config/fleet/crews/o/r
mkdir -p "$crew" "$FAKE/prs" "$FAKE/compare" "$work/bin"
git config --global user.name Tester
git config --global user.email tester@example.com
git config --global init.defaultBranch main

# One pull request, $FAKE/pr at commit $FAKE/sha, answers for every number, unless
# $FAKE/prs/<number> exists. $FAKE/compare/<base>...<head> is GitHub's answer
# for that pair.
cat >"$work/bin/gh" <<'GH'
#!/usr/bin/env bash
pair=${2##*/compare/}
[[ $* =~ (n=|pr\ view\ )([0-9]+) ]] && pr=$FAKE/prs/${BASH_REMATCH[2]}
[ -e "${pr:-}" ] || pr=$FAKE/pr
case "$*" in
  "extension list") cat "$FAKE/extensions" && [ ! -e "$FAKE/no-list" ] ;;
  *stacks*) cat "$FAKE/stacks" ;;
  *compare/*) if [ -e "$FAKE/compare/$pair" ]; then jq -r "$4" "$FAKE/compare/$pair"
    elif [[ $pair == main...* ]]; then cat "$FAKE/behind"
    else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
  *graphql*StatusContext{state\ context}*) cat "$pr" ;;
  *pulls/*/files*) echo '[{"filename":"a.txt"}]' ;;
  "repo clone "*) git clone -q "$FAKE/repo" "$4" ;;
  "signoff "*) [ ! -e "$FAKE/refuse" ] && [ "$GH_REPO" = o/r ] && echo "$*" >>"$FAKE/signed" ;;
  "pr merge "*) touch "$FAKE/merged" ;;
  "stack merge "*) echo "$GH_REPO $*" >"$FAKE/merged" ;;
  "pr view "*"--json headRefOid "*) jq -r .data.repository.pullRequest.headRefOid "$pr" ;;
  "pr view "*) if [ "$pr" = "$FAKE/pr" ]; then echo "MERGED $(cat "$FAKE/sha")"
    else echo "MERGED $(jq -r .data.repository.pullRequest.headRefOid "$pr")"; fi ;;
  "api repos/o/r --jq .default_branch") echo main ;;
  *) echo "fake gh: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/bin/gh"
export PATH=$work/bin:$PATH

failed=0 count=0
# expect <exit code> <first word of the last line> <command...>
expect() {
  local want=$1 word=$2 out code=0
  shift 2
  out=$("$@" 2>&1) || code=$?
  count=$((count + 1))
  if [ "$code" != "$want" ] || [[ $(tail -1 <<<"$out") != "$word"* ]]; then
    echo "case $count: expected $want $word, got $code: $out"
    failed=1
  fi
}
check() { count=$((count + 1)); "$@" || { echo "case $count failed: $*"; failed=1; }; }
# checks <body of the sign-off script>: writes it, and makes a new commit.
checks() {
  printf '#!/bin/sh\n%s\n' "$1" >"$crew/signoff"
  chmod +x "$crew/signoff"
  date +%s%N >"$FAKE/repo/file"
  git -C "$FAKE/repo" add -A
  git -C "$FAKE/repo" commit -qm x
  sha=$(git -C "$FAKE/repo" rev-parse HEAD)
  echo "$sha" >"$FAKE/sha"
  rm -f "$FAKE/signed"
}
git init -q "$FAKE/repo"
echo 0 >"$FAKE/behind"
echo '[]' >"$FAKE/stacks"
signoff_extension='gh signoff	basecamp/gh-signoff	v0'
echo "$signoff_extension" >"$FAKE/extensions"
echo '{"merge":"all","signoff":"signoff"}' >"$crew/crew.json"

# run-signoff.sh
checks "[ -z \"\$SECRET_TOKEN\" ] && [ \"\$CI\" = true ] && touch '$FAKE/ran'"
expect 0 SIGNED bash "$signoff" o/r "$sha"
check test -f "$FAKE/ran"
check grep -qx "signoff create --commit $sha" "$FAKE/signed"
check test -z "$(find "$XDG_CACHE_HOME/fleet-signoff" -maxdepth 1 -name 'run.*')"
# gh is still writing when the extension is found: the rest of the list is far
# more than a pipe holds.
{ echo "$signoff_extension"; seq 200000; } >"$FAKE/extensions"
rm -f "$FAKE/signed"
expect 0 SIGNED bash "$signoff" o/r "$sha"
check grep -qx "signoff create --commit $sha" "$FAKE/signed"
rm -f "$FAKE/signed"
echo 'gh stack	github/gh-stack	v0' >"$FAKE/extensions"
expect 5 "ERROR: the gh-signoff extension is not installed" bash "$signoff" o/r "$sha"
echo "$signoff_extension" >"$FAKE/extensions"
touch "$FAKE/no-list"
expect 5 "ERROR: gh could not list its extensions" bash "$signoff" o/r "$sha"
rm "$FAKE/no-list"
check test ! -e "$FAKE/signed"
echo 2 >"$FAKE/behind"
expect 4 UPDATE bash "$signoff" o/r "$sha"
echo 0 >"$FAKE/behind"
# The commit asked for, not the branch's tip.
old=$sha
checks "[ \"\$(git rev-parse HEAD)\" = $old ]"
expect 0 SIGNED bash "$signoff" o/r "$old"
check grep -qx "signoff create --commit $old" "$FAKE/signed"
rm -f "$FAKE/signed"
touch "$FAKE/refuse"
expect 5 ERROR bash "$signoff" o/r "$old"
rm "$FAKE/refuse"
checks 'exit 137'
expect 1 "FAILED: o/r@$sha, signoff: exit code 137" bash "$signoff" o/r "$sha"

# Runs wait for each other, and one that is stopped takes its checks along.
checks "echo \$\$ >'$FAKE/pid'; sleep 30"
bash "$signoff" o/r "$sha" >/dev/null 2>&1 &
run=$!
for _ in $(seq 100); do [ ! -s "$FAKE/pid" ] || break; sleep 0.1; done
check test -s "$FAKE/pid"
expect 124 waiting timeout 1 bash "$signoff" o/r "$sha"
stopping=$SECONDS
kill "$run"
wait "$run" || true
check test $((SECONDS - stopping)) -lt 10
check test ! -e "/proc/$(cat "$FAKE/pid")"
check test ! -e "$FAKE/signed"
check test -z "$(find "$XDG_CACHE_HOME/fleet-signoff" -maxdepth 1 -name 'run.*')"

# A killed run leaves a copy, here with a read-only folder, for the next.
mkdir -p "$XDG_CACHE_HOME/fleet-signoff/run.dead/x"
touch "$XDG_CACHE_HOME/fleet-signoff/run.dead/x/y"
chmod 500 "$XDG_CACHE_HOME/fleet-signoff/run.dead/x"
# What the checks leave running does not hold the lock.
checks 'mkdir ro && touch ro/x && chmod 500 ro && setsid sleep 15 >/dev/null 2>&1 &'
expect 0 SIGNED bash "$signoff" o/r "$sha"
check test -z "$(find "$XDG_CACHE_HOME/fleet-signoff" -maxdepth 1 -name 'run.*')"
expect 0 SIGNED timeout 10 bash "$signoff" o/r "$sha"

checks 'echo broken; exit 3'
expect 1 FAILED bash "$signoff" o/r "$sha"
check grep -q "signoff fail --commit $sha" "$FAKE/signed"
checks 'sleep 20'
SIGNOFF_TIMEOUT=1 expect 1 FAILED bash "$signoff" o/r "$sha"
expect 5 ERROR bash "$signoff" o/r "${sha//[0-9]/0}"
expect 2 usage bash "$signoff" o/r main
echo '{"signoff":"../evil"}' >"$crew/crew.json"
expect 5 ERROR bash "$signoff" o/r "$sha"
echo '{"signoff":"missing"}' >"$crew/crew.json"
expect 5 ERROR bash "$signoff" o/r "$sha"
expect 5 "ERROR: there is no crew plan" bash "$signoff" o/none "$sha"
echo '{"merge":"all"}' >"$crew/crew.json"
expect 3 NONE bash "$signoff" o/r "$sha"

# merge-gate.sh: pr <context> <state>
pr() {
  jq -n --arg sha "$sha" --arg context "$1" --arg state "$2" '{data: {repository: {
    defaultBranchRef: {name: "main"}, mergeQueue: null, viewerDefaultMergeMethod: "SQUASH",
    pullRequest: {state: "OPEN", isDraft: false, isCrossRepository: false, baseRefName: "main", headRefName: "x",
      headRefOid: $sha, changedFiles: 1, mergeStateStatus: "CLEAN", reviewDecision: null, autoMergeRequest: null,
      reviewThreads: {totalCount: 0, nodes: []}, timelineItems: {nodes: []},
      commits: {nodes: [{commit: {oid: $sha, statusCheckRollup: {contexts: {totalCount: 2, nodes: [
        {status: "COMPLETED", conclusion: "SUCCESS"}, {context: $context, state: $state}]}}}}]}}}}}' >"$FAKE/pr"
}
pr other SUCCESS
expect 0 OK bash "$gate" o/r "3:$sha"
expect 0 OK bash "$gate" O/R "3:$sha"
expect 1 "OWNER: the merge level is 'missing'" bash "$gate" o/none "3:$sha"
echo '{"merge":"all","signoff":"signoff"}' >"$crew/crew.json"
expect 1 "OWNER: #3: the reviewer has not signed" bash "$gate" --merge o/r "3:$sha"
check test ! -e "$FAKE/merged"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup = null' "$FAKE/pr" >"$FAKE/pr2" && mv "$FAKE/pr2" "$FAKE/pr"
expect 1 "OWNER: #3: the reviewer has not signed" bash "$gate" --merge o/r "3:$sha"
pr signoff FAILURE
expect 1 "OWNER: #3: a check failed" bash "$gate" o/r "3:$sha"
pr signoff SUCCESS
echo 1 >"$FAKE/behind"
expect 5 UPDATE bash "$gate" --merge o/r "3:$sha"
echo 0 >"$FAKE/behind"
expect 0 OK bash "$gate" o/r "3:$sha"
expect 0 MERGED bash "$gate" --merge o/r "3:$sha"
echo '{"merge":"peer-review","signoff":"signoff"}' >"$crew/crew.json"
expect 1 OWNER bash "$gate" --merge o/r "3:$sha"

# merge-gate.sh on a stack of three, #3 at the bottom and #5 on top.
s3=$(printf '3%.0s' {1..40}) s4=$(printf '4%.0s' {1..40}) s5=$(printf '5%.0s' {1..40})
stack=("3:$s3" "4:$s4" "5:$s5")
green='{"context": "ci", "state": "SUCCESS"}' signed='{"context": "signoff", "state": "SUCCESS"}'
# layer <number> <sha> <its base> [<check>...]
layer() {
  local n=$1 sha=$2 base=$3
  shift 3
  pr ci SUCCESS
  jq --arg sha "$sha" --arg base "$base" --arg head "b$n" --argjson checks "$(jq -sc . <<<"$*")" '.data.repository.pullRequest |= (
    .headRefOid = $sha | .baseRefName = $base | .headRefName = $head | .commits.nodes[0].commit |= (.oid = $sha
      | .statusCheckRollup = if $checks == [] then null else {contexts: {totalCount: ($checks | length), nodes: $checks}} end))' "$FAKE/pr" >"$FAKE/prs/$n"
}
# contains <base> <head> <the commit where they meet> <behind_by>
contains() { jq -n --arg meet "$3" --argjson behind "$4" '{status: (if $behind == 0 then "ahead" else "diverged" end), ahead_by: 1, behind_by: $behind, merge_base_commit: {sha: $meet}}' >"$FAKE/compare/$1...$2"; }
# with <number> <jq edit>: changes what GitHub says about a pull request.
with() { jq ".data.repository.pullRequest |= ($2)" "$FAKE/prs/$1" >"$FAKE/pr2" && mv "$FAKE/pr2" "$FAKE/prs/$1"; }
# reset: the top is signed, the layers below have only another green check.
reset() {
  rm -f "$FAKE/merged" "$FAKE"/compare/*
  layer 3 "$s3" main "$green"
  layer 4 "$s4" b3 "$green"
  layer 5 "$s5" b4 "$signed"
  contains "$s3" "$s5" "$s3" 0
  contains "$s4" "$s5" "$s4" 0
}
echo '[{"open": true, "pull_requests": [{"number": 3, "state": "open"}, {"number": 4, "state": "open"}, {"number": 5, "state": "open"}]}]' >"$FAKE/stacks"
echo '{"merge":"all","signoff":"signoff"}' >"$crew/crew.json"
reset
expect 0 OK bash "$gate" o/r "${stack[@]}"
check test ! -e "$FAKE/merged"
expect 0 "MERGED: 3,4,5" bash "$gate" --merge o/r "${stack[@]}"
check grep -qx "o/r stack merge 5 --yes --squash" "$FAKE/merged"
expect 1 "OWNER: list the whole stack" bash "$gate" o/r "${stack[@]:0:2}"
# The top's sign-off covers lower layers without a check of their own.
layer 3 "$s3" main
layer 4 "$s4" b3 '{"status": "COMPLETED", "conclusion": "SKIPPED"}' '{"status": "COMPLETED", "conclusion": "NEUTRAL"}'
expect 0 "MERGED: 3,4,5" bash "$gate" --merge o/r "${stack[@]}"
# Not without a sign-off script.
rm -f "$FAKE/merged"
echo '{"merge":"all"}' >"$crew/crew.json"
expect 1 "OWNER: #3: its checks are missing" bash "$gate" --merge o/r "${stack[@]}"
layer 3 "$s3" main "$green"
expect 1 "OWNER: #4: no check ran" bash "$gate" --merge o/r "${stack[@]}"
layer 4 "$s4" b3 "$green"
rm "$FAKE"/compare/*
expect 0 OK bash "$gate" o/r "${stack[@]}"
echo '{"merge":"all","signoff":"signoff"}' >"$crew/crew.json"
# Only the top's sign-off counts.
reset
layer 3 "$s3" main "$signed"
layer 4 "$s4" b3 "$signed"
layer 5 "$s5" b4 "$green"
expect 1 "OWNER: #5: the reviewer has not signed" bash "$gate" --merge o/r "${stack[@]}"
layer 5 "$s5" b4
expect 1 "OWNER: #5: the reviewer has not signed" bash "$gate" --merge o/r "${stack[@]}"
# The top has to contain every layer, not only the one below it.
reset
contains "$s3" "$s5" "$sha" 1
expect 1 "OWNER: #3: the top of the stack, #5, does not contain its commit" bash "$gate" --merge o/r "${stack[@]}"
reset
contains "$s4" "$s5" "$s3" 1
expect 1 "OWNER: #4: the top of the stack, #5, does not contain its commit" bash "$gate" --merge o/r "${stack[@]}"
# GitHub can't answer, or answers something else.
reset
rm "$FAKE/compare/$s3...$s5"
expect 1 "OWNER: #3: could not check that the top of the stack" bash "$gate" --merge o/r "${stack[@]}"
echo '{}' >"$FAKE/compare/$s3...$s5"
expect 1 "OWNER: #3: could not check that the top of the stack" bash "$gate" --merge o/r "${stack[@]}"
# Only the top must not be behind the default branch.
reset
contains main "$s5" "$sha" 2
expect 5 "UPDATE: #5" bash "$gate" --merge o/r "${stack[@]}"
reset
contains main "$s3" "$sha" 2
expect 0 OK bash "$gate" o/r "${stack[@]}"
# GitHub's own merge state still counts on every layer.
with 3 '.mergeStateStatus = "BEHIND"'
expect 5 "UPDATE: #3" bash "$gate" --merge o/r "${stack[@]}"
# So do the checks a lower layer has.
reset
layer 4 "$s4" b3 "$green" '{"status": "COMPLETED", "conclusion": "FAILURE"}'
expect 1 "OWNER: #4: a check failed" bash "$gate" --merge o/r "${stack[@]}"
layer 4 "$s4" b3 "$green" '{"context": "signoff", "state": "FAILURE"}'
expect 1 "OWNER: #4: a check failed" bash "$gate" --merge o/r "${stack[@]}"
layer 4 "$s4" b3 "$green" '{"status": "IN_PROGRESS", "conclusion": null}'
expect 4 "WAIT: #4" bash "$gate" --merge o/r "${stack[@]}"
layer 4 "$s4" b3 "$green"
# A list of checks that is not all there: too long, cut short or missing.
for contexts in '.totalCount = 101' '.totalCount = 2' '.nodes = []' '.nodes = null'; do
  layer 4 "$s4" b3 "$green"
  with 4 ".commits.nodes[0].commit.statusCheckRollup.contexts |= ($contexts)"
  expect 1 "OWNER: #4: its checks are missing or too many to read" bash "$gate" --merge o/r "${stack[@]}"
done
reset
with 5 '.commits.nodes[0].commit.statusCheckRollup.contexts.totalCount = 101'
expect 1 "OWNER: #5: its checks are missing or too many to read" bash "$gate" --merge o/r "${stack[@]}"
# What has nothing to do with checks is asked of every layer.
while IFS='|' read -r edit why; do
  reset
  with 4 "$edit"
  expect 1 "OWNER: #4: $why" bash "$gate" --merge o/r "${stack[@]}"
done <<'EDITS'
.state = "CLOSED"|it is CLOSED
.isDraft = true|it is a draft
.isCrossRepository = true|it comes from a fork
.baseRefName = "main"|it targets main, not b3
.headRefOid = "moved"|its commit is not the one reviewed
.autoMergeRequest = {}|auto-merge is on
.reviewDecision = "CHANGES_REQUESTED"|its review decision is
.reviewThreads.nodes = [{"isResolved": false}]|it has open review threads
.mergeStateStatus = "BLOCKED"|GitHub calls its merge state BLOCKED
.changedFiles = 2|could not list every file
EDITS
# With --merge the script compares the commits twice, so check the first alone.
reset
with 4 '.headRefOid = "moved"'
expect 1 "OWNER: #4: its commit is not the one reviewed" bash "$gate" o/r "${stack[@]}"
check test ! -e "$FAKE/merged"
# A single pull request needs its own sign-off.
echo '[]' >"$FAKE/stacks"
layer 3 "$s3" main "$green"
expect 1 "OWNER: #3: the reviewer has not signed" bash "$gate" --merge o/r "3:$s3"
layer 3 "$s3" main
expect 1 "OWNER: #3: the reviewer has not signed" bash "$gate" --merge o/r "3:$s3"
check test ! -e "$FAKE/merged"
rm "$FAKE"/prs/*

# usage.sh: every query is written down, one per line.
cat >"$work/bin/gcx" <<'GCX'
#!/usr/bin/env bash
query=$*
echo "${query//$'\n'/ }" >>"$FAKE/queries"
case "$*" in
  *"$(cat "$FAKE/gcx-fails")"*) exit 1 ;;
  *"$(cat "$FAKE/gcx-empty")"*) echo '{"status":"success","data":{"result":[]}}' ;;
  *skill_activated*) echo '{"status":"success","data":{"result":[{"metric":{"skill_name":"used"},"value":[1,"2"]}]}}' ;;
  *) echo '{"status":"success","data":{"result":[{"metric":{"x":"r"},"value":[1,"86400"]}]}}' ;;
esac
GCX
chmod +x "$work/bin/gcx"
fake() { echo "${1:-nothing}" >"$FAKE/gcx-fails"; echo "${2:-nothing}" >"$FAKE/gcx-empty"; : >"$FAKE/queries"; }
mkdir -p "$HOME/.claude/skills/used" "$HOME/.claude/skills/idle"
touch "$HOME/.claude/skills/used/SKILL.md" "$HOME/.claude/skills/idle/SKILL.md"
echo '{"bots":[{"role":"lead","name":"R Lead"}]}' >"$crew/crew.json"
fake
expect 0 "installed skill with no recorded use" bash "$usage" o/r
check test "$(bash "$usage" o/r | grep -c 'installed skill with')" = 1
check grep -q 'R Lead' <(bash "$usage" O/R)
# Without --machine, no query reaches beyond this user, and none asks for log lines.
me=$(id -un)
fake; bash "$usage" o/r >/dev/null
check test "$(tail -n +2 "$FAKE/queries" | grep -cvE "(fleet_context|user_name)=\"$me\"")" = 0
check test "$(grep -c 'logs query' "$FAKE/queries")" = 0
fake; bash "$usage" --machine o/r >/dev/null
check test "$(grep -c 'logs query' "$FAKE/queries")" = 0
check grep -q 'fleet_context!=""' "$FAKE/queries"
fake commit_count
expect 1 "FAILED: commits" bash "$usage" o/r
fake nothing api_error
check grep -qP 'failed model requests\t-\tnone' <(bash "$usage" o/r)
fake min_over_time
expect 3 "NO DATA" bash "$usage" o/r
# Only the crew's bots are counted, and a name is no pattern.
fake; echo '{"bots":[{"role":"lead","name":"R Lead"},{"role":"builder","name":"R (x)"}]}' >"$crew/crew.json"
bash "$usage" o/r >/dev/null
check grep -qF 'orca_bot=~"R Lead|R .x."' "$FAKE/queries"
fake; echo '{"bots":' >"$crew/crew.json"
expect 1 "FAILED: the crew plan" bash "$usage" o/r
check test "$(grep -c orca_agent_session_info "$FAKE/queries")" = 0
rm "$crew/crew.json"
check grep -q 'no crew plan for o/r' <(bash "$usage" o/r)
fake nothing min_over_time
expect 3 "NO DATA" bash "$usage" o/r
fake
expect 2 usage bash "$usage"
expect 2 usage bash "$usage" --days 0 o/r
expect 2 usage bash "$usage" --days 31 o/r
expect 2 usage bash "$usage" 'o/r"} or up'
check test ! -s "$FAKE/queries"

[ "$failed" = 0 ] || exit 1
echo "crew-scripts: $count cases passed"
