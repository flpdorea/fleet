#!/usr/bin/env bash
# The part of the merge check a script can decide. It reads everything live
# from GitHub, and the merge level from the crew's folder on this machine
# (~/.config/fleet/crews/<owner>/<repo>), so run it with --merge only once the reviewer has answered.
#
#   merge-gate.sh [--low-risk] [--merge] <owner/repo> <pr>:<sha>...
#
# List a stack bottom to top, all of it. <sha> is the full commit the reviewer
# passed. --low-risk says the reviewer called every pull request low-risk.
# Without --merge it only checks. The first word of its last line says what to
# do, and the exit code goes with it:
#   0 OK or MERGED
#   1 OWNER       not merged, the owner decides
#   2             usage error
#   3 UNVERIFIED  the merge was started, but its result is not the reviewed one
#   4 WAIT        not merged, GitHub is still working: run it again later
#   5 UPDATE      not merged, the branch is behind its base
set -euo pipefail

owner() { echo "OWNER: $*"; exit 1; }
unverified() { echo "UNVERIFIED: $*"; exit 3; }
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
owned='(^|/)\.(orca|claude|claude-plugin|agents|codex|cursor|gemini|windsurf|roo|opencode|kiro|junie|amazonq|continue|vscode|devcontainer)/'
owned+='|(^|/)\.(github|gitlab|circleci|buildkite|forgejo|gitea|woodpecker|husky|githooks)/'
owned+='|(^|/)(CLAUDE|CLAUDE\.local|AGENTS|GEMINI|SKILL|SOUL|CREW)\.md(\.tmpl)?$|(^|/)merge-gate\.sh$'
owned+='|(^|/)(\.mcp|opencode|(claude-)?settings(\.local)?)\.json$|(^|/)\.(cursorrules|windsurfrules|clinerules|goosehints|aider\.conf\.yml)$'
owned+='|(^|/)(orca\.yaml|CODEOWNERS|Jenkinsfile|(azure|bitbucket)-pipelines\.yml|\.(gitlab-ci|travis|drone|woodpecker)\.yml|\.pre-commit-config\.yaml|\.?lefthook\.ya?ml)$'
owned+='|(^|/)\.env'

# The crew plan is kept outside the project, so no pull request can change it.
plan=$(cat "$HOME/.config/fleet/crews/${repo,,}/crew.json" 2>/dev/null) || plan=
level=$(jq -r '.merge // empty' <<<"$plan" 2>/dev/null) || level=
case $level in
  all) ;;
  low-risk) $low_risk || owner "the crew merges only low-risk changes, and the reviewer did not call this one low-risk" ;;
  *) owner "the merge level is '${level:-missing}'" ;;
esac
# A plan that names a sign-off script wants the reviewer's sign-off (its signoff
# skill) on the last commit listed. In a stack, which merges whole, that covers
# the layers below, so they may have no checks. Those they have still count.
signoff=$(jq -r 'if (.signoff // "") != "" then "yes" else "no" end' <<<"$plan")

# A stack merges whole or not at all.
stacked=$(gh api --paginate "repos/$repo/stacks?per_page=100" |
  jq -rs --argjson pr "${numbers[0]}" 'if length == 0 or any(.[]; type != "array") then error("no stack list") else . end
    | [.[][] | select(.open)
    | select(any(.pull_requests[]; .number == $pr))][0]
    | if . == null then "none" else [.pull_requests[] | select(.state == "open") | .number] | map(tostring) | join(",") end')
[ "$stacked" != none ] || stacked=${numbers[0]}
[ "$stacked" = "$wanted" ] || owner "list the whole stack, bottom to top: ${stacked:-could not read it}"

# shellcheck disable=SC2016 # GraphQL variables, not the shell's
query='query($owner:String!,$name:String!,$n:Int!){repository(owner:$owner,name:$name){
  defaultBranchRef{name} mergeQueue{id} viewerDefaultMergeMethod
  pullRequest(number:$n){state isDraft isCrossRepository baseRefName headRefName headRefOid changedFiles
    mergeStateStatus reviewDecision autoMergeRequest{enabledAt}
    reviewThreads(first:100){totalCount nodes{isResolved}}
    timelineItems(last:1,itemTypes:[READY_FOR_REVIEW_EVENT]){nodes{... on ReadyForReviewEvent{createdAt}}}
    commits(last:1){nodes{commit{oid statusCheckRollup{contexts(first:100){totalCount nodes{
      ... on CheckRun{status conclusion} ... on StatusContext{state context}}}}}}}}}}'

last=${!#}
top=${last%%:*} top_sha=${last#*:}
base=
for arg in "$@"; do
  n=${arg%%:*} sha=${arg#*:}
  # What shows that its checks passed: its own, a sign-off too, or the top's.
  proof=checks
  if [ "$signoff" = yes ]; then
    proof=top
    [ "$n" != "$top" ] || proof=signoff
  fi
  # GitHub works out the merge state on demand: UNKNOWN means ask again.
  for try in 1 2 3 4 5; do
    data=$(gh api graphql -f owner="${repo%%/*}" -f name="${repo#*/}" -F n="$n" -f query="$query" | jq -ce '.data.repository | select(.pullRequest)')
    [ "$(jq -r .pullRequest.mergeStateStatus <<<"$data")" = UNKNOWN ] && [ "$try" -lt 5 ] || break
    sleep "${GATE_SLEEP:-3}"
  done
  default=$(jq -r .defaultBranchRef.name <<<"$data")
  method=$(jq -r '.viewerDefaultMergeMethod | ascii_downcase' <<<"$data")
  reason=$(jq -r --arg sha "$sha" --arg base "${base:-$default}" --arg proof "$proof" '
    .mergeQueue as $queue | .pullRequest as $p
    | ($p.commits.nodes[0].commit) as $c | ($c.statusCheckRollup.contexts) as $checks | ($checks.nodes // []) as $nodes
    | if $queue != null then "the branch has a merge queue"
      elif $p.state != "OPEN" then "it is \($p.state)"
      elif $p.isDraft then "it is a draft"
      elif $p.isCrossRepository then "it comes from a fork"
      elif $p.baseRefName != $base then "it targets \($p.baseRefName), not \($base)"
      elif $p.headRefOid != $sha or $c.oid != $sha then "its commit is not the one reviewed"
      elif $p.autoMergeRequest != null then "auto-merge is on"
      elif ($p.reviewDecision // "APPROVED") != "APPROVED" then "its review decision is \($p.reviewDecision)"
      elif $p.reviewThreads.totalCount > 100 or any($p.reviewThreads.nodes[]; .isResolved | not) then "it has open review threads"
      elif any($p.timelineItems.nodes[]; (.createdAt | fromdate) > now - 180) then "WAIT it was marked ready under three minutes ago, so checks may still start"
      elif $proof == "signoff" and $checks == null then "the reviewer has not signed it off"
      elif ($proof != "top" and $checks == null) or $checks.totalCount > 100 or ($proof == "top" and ($checks.totalCount // 0) != ($nodes | length)) then "its checks are missing or too many to read"
      elif any($nodes[]; (.conclusion // .state // "PENDING") as $r | ["SUCCESS","SKIPPED","NEUTRAL","PENDING","EXPECTED"] | index($r) | not) then "a check failed"
      elif any($nodes[]; (.conclusion // .state // "PENDING") as $r | ["PENDING","EXPECTED"] | index($r)) then "WAIT checks are still running"
      elif $proof != "top" and all($nodes[]; (.conclusion // .state) != "SUCCESS") then "no check ran"
      elif $proof == "signoff" and all($nodes[]; (.context // "" | ascii_downcase) != "signoff" or .state != "SUCCESS") then "the reviewer has not signed it off"
      elif $p.mergeStateStatus == "UNKNOWN" then "WAIT GitHub has not worked out its merge state"
      elif $p.mergeStateStatus == "BEHIND" then "UPDATE its branch is behind \($p.baseRefName)"
      elif $p.mergeStateStatus != "CLEAN" then "GitHub calls its merge state \($p.mergeStateStatus)"
      else "ok" end' <<<"$data")
  case $reason in
    ok) ;;
    "WAIT "*) echo "WAIT: #$n: ${reason#WAIT }"; exit 4 ;;
    "UPDATE "*) echo "UPDATE: #$n: ${reason#UPDATE }"; exit 5 ;;
    *) owner "#$n: ${reason:-could not check it}" ;;
  esac

  # The sign-off ran on the top commit alone, so it only holds while that commit
  # contains everything on the default branch, and only covers the layers whose
  # reviewed commit it contains: then that commit is where the two meet.
  if [ "$proof" = top ]; then
    meet=$(gh api "repos/$repo/compare/$sha...$top_sha" --jq .merge_base_commit.sha) && [[ $meet =~ ^[0-9a-f]{40}$ ]] ||
      owner "#$n: could not check that the top of the stack, #$top, contains its commit"
    [ "$meet" = "$sha" ] || owner "#$n: the top of the stack, #$top, does not contain its commit, so the sign-off does not cover it"
  elif [ "$proof" = signoff ]; then
    behind=$(gh api "repos/$repo/compare/$default...$sha" --jq .behind_by)
    [ "$behind" = 0 ] || { echo "UPDATE: #$n: its branch is $behind commits behind $default, so its sign-off no longer holds"; exit 5; }
  fi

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
failed=false
if [ $# = 1 ]; then
  # GitHub refuses if the head moved from the reviewed commit.
  gh pr merge "$n" --repo "$repo" "--$method" --match-head-commit "$sha" || failed=true
else
  # gh stack merge cannot pin commits, so compare them right before, and
  # again afterwards.
  for arg in "$@"; do
    head=$(gh pr view "${arg%%:*}" --repo "$repo" --json headRefOid -q .headRefOid)
    [ "$head" = "${arg#*:}" ] || owner "#${arg%%:*}: its commit is not the one reviewed"
  done
  GH_REPO=$repo gh stack merge "$top" --yes "--$method" || failed=true
fi
# From here on something may have merged, even if the command failed: only
# GitHub saying otherwise makes it not merged.
if $failed; then
  states=$(for n in "${numbers[@]}"; do gh pr view "$n" --repo "$repo" --json state -q .state 2>/dev/null || echo unreadable; done | sort -u)
  [ "$states" != OPEN ] || owner "GitHub refused the merge"
fi
for arg in "$@"; do
  for try in 1 2 3 4 5 6 7 8 9 10; do
    state=$(gh pr view "${arg%%:*}" --repo "$repo" --json state,headRefOid -q '.state + " " + .headRefOid' 2>/dev/null) || state=unreadable
    [[ $state != MERGED* ]] && [ "$try" -lt 10 ] || break
    sleep "${GATE_SLEEP:-3}"
  done
  [ "$state" = "MERGED ${arg#*:}" ] || unverified "#${arg%%:*} is '$state', expected 'MERGED ${arg#*:}'"
done
echo "MERGED: $wanted"
