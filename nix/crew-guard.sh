# Claude Code PreToolUse hook (homes/claude-settings.json) for bot crews. It
# keeps two promises of the crew rules (homes/bots/CREW.md.tmpl):
#   - only the reviewer signs off a commit, with its signoff skill;
#   - a bot merges only with the lead's merge-check skill, whose script
#     requires the sign-off. In a crew's project, any other session that is
#     about to merge asks first, even with permissions bypassed.
# Sessions and bots outside a crew are left alone. It catches mistakes, not intent: it
# reads the text of a command, which can always be written another way
# (docs/bots.md, "Sign-off"). Any error lets the command through.

input=$(cat)
# Most commands are none of its business: decide that without starting jq.
case $input in
  *signoff* | *statuses* | *[mM]erge*) ;;
  *) exit 0 ;;
esac

# Split the command into simple ones and name what they do: "sign", "merge",
# "signoff-script", "merge-script", or "cd <folder>". Text a command only
# carries (a quoted message, a heredoc) is not a command.
found=$(jq -r '
  def words: [scan("\\S+")];
  def unwrap: if length > 0 and (.[0] | test("^(\\w+=.*|if|then|elif|else|while|until|do|!|time|exec|command|env|xargs|nohup|nice|setsid|stdbuf|timeout|-.*|[0-9.]+[smhd]?)$"))
    then .[1:] | unwrap else . end;
  def positional: if length == 0 then []
    elif .[0] | test("^(-R|--repo|--hostname)$") then .[2:] | positional
    elif .[0] | startswith("-") then .[1:] | positional
    else [.[0]] + (.[1:] | positional) end;
  (.tool_input.command // "") as $raw
  | $raw
  | gsub("\\\\\n"; " ")
  | gsub("(?<open><<-?[ \t]*[\"\u0027]?(?<tag>\\w+)[^\n]*)\n(?:[^\n]*\n)*?[ \t]*\\k<tag>(?=\n|$)"; .open)
  | gsub("(?<c>\\s-\\w*c|\\beval)\\s+(?:\u0027(?<s>[^\u0027]*)\u0027|\"(?<d>(?:\\\\.|[^\"\\\\])*)\")"; "\(.c) ; \(.s // .d) ; ")
  | gsub("\u0027(?<s>[^\u0027]*)\u0027|\"(?<d>(?:\\\\.|[^\"\\\\])*)\"";
      if .s == null and (.d | test("\\$\\(|`")) then " ; \(.d) ; "
      else (.s // .d) | if test("\\s") then "TEXT" else . end end)
  | splits("[;&|(){}`\n]+") | words | unwrap | select(length > 0)
  | if .[0] | test("^((.*/)?(ba)?sh|source|\\.)$") then .[1:] | unwrap else . end | select(length > 0)
  | . as $w
  | if $w[0] == "cd" then "cd \($w[1] // "")"
    elif $w[0] | endswith("run-signoff.sh") then "signoff-script"
    elif $w[0] | endswith("merge-gate.sh") then select($w | index("--merge")) | "merge-script"
    elif ($w[0] | test("^(.*/)?gh$") | not) or any($w[]; . == "--help" or . == "-h") then empty
    else ($w[1:] | positional) as $p
      | if $p[0] == "signoff" then
          select($w[($w | index("signoff")) + 1] // "" | test("^(status|check|contexts|completion|version|help|--version)$") | not) | "sign"
        elif ($p[0] == "pr" or $p[0] == "stack") and $p[1] == "merge" then select($w | index("--disable-auto") | not) | "merge"
        elif $p[0] == "api" then
          (select($raw | test("/statuses/")) | "sign"),
          (select($raw | test("/merges\\b|mergePullRequest|enablePullRequestAutoMerge|mergeBranch")
            or test("/pulls/[^/\\s]+/merge\\b") and test("\\bPUT\\b"; "i")) | "merge")
        else empty end
    end' <<<"$input" 2>/dev/null) || exit 0
grep -qv '^cd ' <<<"$found" || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0

# A bot's session starts in its own folder, ~/.orca/bots/<name>, which holds
# the skills of its role. The SOUL.md of a crew's bot names its crew file.
bot=
for dir in "${CLAUDE_PROJECT_DIR:-}" "$cwd"; do
  case $dir in
    "$HOME"/.orca/bots/?*)
      name=${dir#"$HOME"/.orca/bots/}
      home=$HOME/.orca/bots/${name%%/*}
      ! grep -qsF '.orca/crew.md' "$home/SOUL.md" || bot=$home
      break
      ;;
  esac
done
# Any other session counts when it is in a crew's project, or goes there.
if [ -z "$bot" ]; then
  crew=false
  while read -r dir; do
    case $dir in
      [~] | [~]/*) dir=$HOME${dir#[~]} ;;
      /*) ;;
      *) dir=$cwd/$dir ;;
    esac
    top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || continue
    [ ! -f "$top/.orca/crew.json" ] || crew=true
  done < <(echo .; sed -n 's/^cd //p' <<<"$found")
  $crew || exit 0
fi

decide() {
  jq -nc --arg decision "$1" --arg reason "$2" '{hookSpecificOutput: {
    hookEventName: "PreToolUse", permissionDecision: $decision, permissionDecisionReason: $reason}}'
  exit 0
}
has() { grep -qx "$1" <<<"$found"; }

if has sign || { has signoff-script && [ ! -f "$bot/skills/signoff/run-signoff.sh" ]; }; then
  decide deny "Only the crew's reviewer signs off a commit, with its signoff skill. Whoever built a change never signs it. Report what you tested on the item and let the lead ask the reviewer for a verdict."
elif has merge || { has merge-script && [ ! -f "$bot/skills/merge-check/merge-gate.sh" ]; }; then
  [ -z "$bot" ] || decide deny "Bots merge only through the lead's merge-check skill (merge-gate.sh), which checks the reviewer's verdict and sign-off. If you are not the lead, hand the item back to it. A merge outside that is the owner's to do."
  decide ask "This project has a bot crew: only its lead merges, or the owner. Go on only if the owner asked for this merge."
fi
