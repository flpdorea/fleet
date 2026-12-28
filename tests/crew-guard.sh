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
mkdir -p "$bots/lead/skills/merge-check" "$bots/reviewer/skills/signoff" "$bots/builder" "$bots/personal" "$HOME/.config/fleet/crews/o/r" "$work/plain"
touch "$bots/lead/skills/merge-check/merge-gate.sh" "$bots/reviewer/skills/signoff/run-signoff.sh" "$HOME/.config/fleet/crews/o/r/crew.json"
for bot in lead reviewer builder; do echo "read $HOME/.config/fleet/crews/o/r/crew.md" >"$bots/$bot/SOUL.md"; done
echo "a bot of no crew" >"$bots/personal/SOUL.md"
git init -q "$work/crew"
git -C "$work/crew" remote add origin git@github.com:O/R.git
git init -q "$work/plain"
git -C "$work/plain" remote add origin https://github.com/o/other

failed=0 count=0
# expect <allow|deny|ask> <folder> <command> [<the session's own folder>]
expect() {
  local out got
  out=$(jq -nc --arg cmd "$3" --arg cwd "$2" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $cmd}}' |
    CLAUDE_PROJECT_DIR=${4-$2} bash -euo pipefail "$guard") || out='{"error":1}'
  got=$(jq -r '.hookSpecificOutput.permissionDecision // "error"' <<<"${out:-null}")
  [ -n "$out" ] || got=allow
  count=$((count + 1))
  [ "$got" = "$1" ] || { echo "expected $1, got $got in ${2##*/}: $3"; failed=1; }
}

sha=0123456789abcdef0123456789abcdef01234567
sign=("gh signoff" "gh signoff create --commit $sha" "gh signoff fail" "gh signoff tests" "cd x && gh signoff"
  "gh -R o/r signoff" "GH_REPO=o/r gh signoff" "gh signoff install" "bash -x skills/signoff/run-signoff.sh o/r $sha"
  "gh api -X POST repos/o/r/statuses/$sha -f state=success" $'git push\ngh signoff' "if true; then gh signoff; fi"
  "gh signoff status || gh signoff create" $'gh signoff check\ngh signoff -f' "nohup gh signoff" "if gh signoff; then echo ok; fi"
  "gh signoff --commit $sha" "timeout 7200 bash skills/signoff/run-signoff.sh o/r $sha" 'x="$(gh signoff)"' "echo 3 | xargs gh signoff"
  $'# it\'s not signed yet\ngh signoff create\necho \'done\'' "mise x -- gh signoff" "sudo gh signoff" "echo \"\$(gh signoff)\"")
merge=("gh pr merge 3 --squash" "gh stack merge 3 --yes" "cd x; gh pr merge 3" "gh --repo o/r pr merge 3" "/usr/bin/gh pr merge"
  "gh api -X PUT repos/o/r/pulls/3/merge" "gh api graphql -f query='mutation{mergePullRequest(input:{})}'" "gh api repos/o/r/merges -f base=main"
  "gh pr -R o/r merge 3" "gh pr --repo o/r merge 3 --squash" "timeout 60 gh pr merge 3" "if gh pr merge 3; then echo; fi"
  "until gh pr merge 3; do sleep 1; done" $'gh pr \\\n  merge 3' "bash -c 'gh pr merge 3'" "env A=b command gh pr merge 3"
  "gh api graphql -f query='mutation{enablePullRequestAutoMerge(input:{})}'" "gh api graphql -f query='mutation{mergeBranch(input:{})}'"
  $'# it\'s green\ngh pr merge 3 --squash --subject \'x\'' "echo it\\'s ready; gh pr merge 3; echo 'x'" "gh api -XPUT repos/o/r/pulls/3/merge"
  "mise exec node@22 -- gh pr merge 3" "timeout -s KILL 60 gh pr merge 3" "env -u X gh pr merge 3" ">log gh pr merge 3" "sh -ec \"gh pr merge 3\"")
fine=("gh signoff status" "gh signoff --commit $sha status" "gh signoff check" "gh pr view 3" "git merge origin/main" "gh pr checks 3" ".orca/signoff"
  "gh api repos/o/r/commits/$sha/statuses" "git commit -m 'explain how gh pr merge works'" "cat skills/signoff/run-signoff.sh"
  "gh stack sync" "grep -c 'gh pr merge' README.md" "rg -c \"gh signoff\" docs" 'git commit -m "docs: explain \`gh pr merge 3\` better"'
  "orca-ide orchestration send --body 'It'\\''s ready; gh pr merge 3 when you like'" $'cat <<\'END-MSG\'\ngh signoff\nEND-MSG' $'cat <<\\EOF\ngh signoff\nEOF'
  $'gh pr create --body "$(cat b.md)\ngh pr merge 3 comes next"' "npm test # then; gh pr merge 3" "cat <<<'gh signoff'"
  "gh signoff status; echo done" 's=$(gh signoff status)' "gh signoff status|cat" "gh pr merge --help"
  "gh pr merge 3 --disable-auto" "gh api repos/o/r/pulls/3/merge" $'git commit -F - <<EOF\ngh signoff\ngh pr merge 3\nEOF'
  "gh pr comment 3 --body \"Next: run (gh signoff) please\"" "orca orchestration send --to bot:lead --body 'ready; gh pr merge 3 when you like'"
  "bash skills/merge-check/merge-gate.sh o/r 3:$sha" "npm test")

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

for cmd in "${sign[@]}" "${merge[@]}"; do
  expect allow "$bots/personal" "$cmd"
done
expect deny "$work/plain" "gh pr merge 3" "$bots/builder"
expect deny "$bots/builder" "gh pr merge 3" ""
expect ask "$work/plain" "cd ../crew && gh pr merge 3"
ln -s "$work/crew" "$HOME/crew"
expect ask "$work/plain" "cd ~/crew && gh pr merge 3"
expect ask "$work/plain" "cd $work/crew && gh pr merge 3"

# A crew's bots read crews, and never change them. The command itself is
# for the owner and the Recruiter; a crew's workers ask first.
for cmd in "fleet crew set hookhouse --merge all" "fleet crew new o/r --project R --bots lead" "fleet crew --json set r --add builder" "/run/current-system/sw/bin/fleet crew set r" "cd / && fleet-crew set r" "fleet crew offer r" "fleet crew setup 'R Builder'"; do
  expect deny "$bots/lead" "$cmd"
  expect allow "$bots/personal" "$cmd"
  expect ask "$work/crew" "$cmd"
  expect allow "$work/plain" "$cmd"
done
for cmd in "fleet crew show r --json" "fleet crew check" "fleet crew roles" "echo 'fleet crew set r --merge all'" "fleet status"; do
  expect allow "$bots/lead" "$cmd"
  expect allow "$work/crew" "$cmd"
done

# However the remote is written, in a worktree, and for a fork of the project.
git -C "$work/crew" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
git -C "$work/crew" worktree add -q "$work/tree"
expect ask "$work/tree" "gh pr merge 3"
for url in https://github.com/o/r https://github.com/o/r/ https://x@github.com/o/r.git ssh://git@github.com/o/r git@alias:o/r; do
  git -C "$work/crew" remote set-url origin "$url"
  expect ask "$work/crew" "gh pr merge 3"
done
git -C "$work/plain" remote add upstream https://github.com/o/r
expect ask "$work/plain" "gh pr merge 3"
# The Recruiter names the crews' folder, but is in no crew.
echo 'crews live in ~/.config/fleet/crews/<owner>/<repo>, with a crew.md each' >"$bots/personal/SOUL.md"
expect allow "$bots/personal" "gh pr merge 3"

[ "$failed" = 0 ] || exit 1
echo "crew-guard: $count cases passed"
