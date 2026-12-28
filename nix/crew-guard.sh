# Claude Code PreToolUse hook (homes/claude-settings.json) for bot crews. It
# keeps two promises of the crew rules (homes/bots/CREW.md.tmpl):
#   - only the reviewer signs off a commit, with its signoff skill;
#   - a bot merges only with the lead's merge-check skill, whose script
#     requires the sign-off. In a crew's project, any other session that is
#     about to merge asks first, even with permissions bypassed.
# Sessions outside a crew are left alone. It catches mistakes, not intent: it
# reads the text of a command, which can always be written another way
# (docs/bots.md, "Sign-off"). Any error lets the command through.

input=$(cat)
# Most commands are none of its business: decide that without starting jq.
case $input in
  *signoff* | *statuses* | *merge*) ;;
  *) exit 0 ;;
esac

cmd=$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# A bot's session starts in its own folder, ~/.orca/bots/<name>, which holds
# the skills of its role.
bot=
for dir in "${CLAUDE_PROJECT_DIR:-}" "$cwd"; do
  case $dir in
    "$HOME"/.orca/bots/?*)
      name=${dir#"$HOME"/.orca/bots/}
      bot=$HOME/.orca/bots/${name%%/*}
      break
      ;;
  esac
done
if [ -z "$bot" ]; then
  top=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null) || exit 0
  [ -f "$top/.orca/crew.json" ] || exit 0
fi

decide() {
  jq -nc --arg decision "$1" --arg reason "$2" '{hookSpecificOutput: {
    hookEventName: "PreToolUse", permissionDecision: $decision, permissionDecisionReason: $reason}}'
  exit 0
}

# Where a command can start: the beginning, a separator or a new line, then
# variables set for it.
nl=$'\n'
start="(^|[;&|({!\`$nl]|(^|[[:space:]])(then|do|else|xargs|exec|command|env|time)[[:space:]])[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*"
gh="$start([^[:space:]]*/)?gh([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+"
script="$start((ba)?sh[[:space:]]+(-[^[:space:]]+[[:space:]]+)*)?[\"']?[^[:space:]]*"
end='([^A-Za-z0-9_-]|$)'

signs=false merges=false
# Only the commands of gh signoff that write a status or a ruleset.
if [[ $cmd =~ ${gh}signoff([[:space:]]+([^[:space:]]+))?  ]]; then
  case ${BASH_REMATCH[-1]} in
    status | check | contexts | completion | version | help | --version | --help | -h) ;;
    *) signs=true ;;
  esac
fi
[[ $cmd =~ ${gh}api$end.*/statuses/ ]] && signs=true
[[ $cmd =~ ${script}run-signoff\.sh$end ]] && [ ! -f "$bot/skills/signoff/run-signoff.sh" ] && signs=true

[[ $cmd =~ ${gh}(pr|stack)[[:space:]]+merge$end ]] && merges=true
[[ $cmd =~ ${gh}api$end.*(/pulls/[^/[:space:]]+/merge|/merges|mergePullRequest|enablePullRequestAutoMerge|mergeBranch)$end ]] && merges=true
[[ $cmd =~ ${script}merge-gate\.sh$end.*--merge$end ]] && [ ! -f "$bot/skills/merge-check/merge-gate.sh" ] && merges=true

if $signs; then
  decide deny "Only the crew's reviewer signs off a commit, with its signoff skill. Whoever built a change never signs it. Report what you tested on the item and let the lead ask the reviewer for a verdict."
elif $merges && [ -n "$bot" ]; then
  decide deny "Bots merge only through the lead's merge-check skill (merge-gate.sh), which checks the reviewer's verdict and sign-off. If you are not the lead, hand the item back to it."
elif $merges; then
  decide ask "This project has a bot crew: only its lead merges, or the owner. Go on only if the owner asked for this merge."
fi
