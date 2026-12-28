#!/usr/bin/env bash
# Checks what nix/crew-guard.sh decides for commands run by a crew's bots, by
# other sessions in a crew's project, and by sessions outside any crew.
#
#   tests/crew-guard.sh
set -euo pipefail
guard=$(cd "$(dirname "$0")/.." && pwd)/nix/crew-guard.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work/home
bots=$HOME/.orca/bots
mkdir -p "$bots/lead/skills/merge-check" "$bots/reviewer/skills/signoff" "$bots/builder" "$work/crew/.orca" "$work/plain"
touch "$bots/lead/skills/merge-check/merge-gate.sh" "$bots/reviewer/skills/signoff/run-signoff.sh" "$work/crew/.orca/crew.json"
git init -q "$work/crew"
git init -q "$work/plain"

failed=0 count=0
# expect <allow|deny|ask> <folder> <command>
expect() {
  local out got
  out=$(jq -nc --arg cmd "$3" --arg cwd "$2" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $cmd}}' |
    CLAUDE_PROJECT_DIR=$2 bash -euo pipefail "$guard") || out='{"error":1}'
  got=$(jq -r '.hookSpecificOutput.permissionDecision // "error"' <<<"${out:-null}")
  [ -n "$out" ] || got=allow
  count=$((count + 1))
  [ "$got" = "$1" ] || { echo "expected $1, got $got in ${2##*/}: $3"; failed=1; }
}

sha=0123456789abcdef0123456789abcdef01234567
sign=("gh signoff" "gh signoff create --commit $sha" "gh signoff fail" "gh signoff tests" "cd x && gh signoff"
  "gh -R o/r signoff" "GH_REPO=o/r gh signoff" "gh signoff install" "bash -x skills/signoff/run-signoff.sh o/r $sha"
  "gh api -X POST repos/o/r/statuses/$sha -f state=success" $'git push\ngh signoff' "if true; then gh signoff; fi")
merge=("gh pr merge 3 --squash" "gh stack merge 3 --yes" "cd x; gh pr merge 3" "gh --repo o/r pr merge 3" "/usr/bin/gh pr merge"
  "gh api -X PUT repos/o/r/pulls/3/merge" "gh api graphql -f query='mutation{mergePullRequest(input:{})}'" "gh api repos/o/r/merges -f base=main")
fine=("gh signoff status" "gh signoff check" "gh pr view 3" "git merge origin/main" "gh pr checks 3" ".orca/signoff"
  "gh api repos/o/r/commits/$sha/statuses" "git commit -m 'explain how gh pr merge works'" "cat skills/signoff/run-signoff.sh"
  "gh stack sync" "bash skills/merge-check/merge-gate.sh o/r 3:$sha" "npm test")

for cmd in "${sign[@]}"; do
  expect deny "$bots/builder" "$cmd"
  expect deny "$work/crew" "$cmd"
  expect allow "$work/plain" "$cmd"
done
for cmd in "${merge[@]}"; do
  expect deny "$bots/builder" "$cmd"
  expect deny "$bots/lead" "$cmd"
  expect ask "$work/crew" "$cmd"
  expect allow "$work/plain" "$cmd"
done
for cmd in "${fine[@]}"; do
  expect allow "$bots/builder" "$cmd"
  expect allow "$work/crew" "$cmd"
done
gate="bash skills/merge-check/merge-gate.sh --merge o/r 3:$sha"
expect allow "$bots/lead" "$gate"
expect deny "$bots/builder" "$gate"
expect ask "$work/crew" "$gate"
expect allow "$bots/reviewer" "bash skills/signoff/run-signoff.sh o/r $sha"
expect deny "$bots/reviewer" "gh signoff --commit $sha"
expect deny "$bots/lead" "bash skills/signoff/run-signoff.sh o/r $sha"

[ "$failed" = 0 ] || exit 1
echo "crew-guard: $count cases passed"
