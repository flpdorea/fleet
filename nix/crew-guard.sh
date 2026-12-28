# Claude Code PreToolUse hook (homes/claude-settings.json) for bot crews. It
# keeps two promises of the crew rules (homes/bots/CREW.md.tmpl):
#   - only the reviewer signs off a commit, with its signoff skill;
#   - a bot merges only with the lead's merge-check skill, whose script
#     requires the sign-off. In a crew's project, any other session that is
#     about to merge asks first, even with permissions bypassed.
#   - a crew's bot never changes a crew's plan or rules (fleet crew), and
#     another session in a crew's project, such as its workers, asks first.
# Sessions and bots outside a crew are left alone. It catches mistakes, not intent: it
# reads the text of a command, which can always be written another way
# (docs/bots.md, "Sign-off"). Any error lets the command through.

input=$(cat)
# Most commands are none of its business: decide that without starting jq.
case $input in
  *signoff* | *statuses* | *[mM]erge* | *fleet*crew*) ;;
  *) exit 0 ;;
esac

# Split the command into simple ones and name what they do: "sign", "merge",
# "signoff-script", "merge-script", "crew", or "cd <folder>". Text a command only
# carries (a quoted message, a heredoc) is not a command.
found=$(jq -r '
  # Drops everything that only carries text, reading left to right as a
  # shell does, and opens what runs: $(...), `...`, sh -c and eval.
  def plain:
    gsub("(?<sh>(?<![\\w-])(?:(?:ba|da|z)?sh(?:\\s+-\\S+)*\\s+-\\w*c|eval))\\s+(?:\u0027(?<a>[^\u0027]*)\u0027|\"(?<b>(?:\\\\.|[^\"\\\\])*)\")
        |(?<esc>\\\\(?:.|\\n))
        |(?<note>(?<![^\\s;&|(])\\#[^\\n]*)
        |(?<!<)<<-?[ \\t]*(?!<)[\"\u0027\\\\]?(?<tag>[\\w.-]+)(?<rest>[^\\n]*)\\n(?:[^\\n]*\\n)*?[ \\t]*\\k<tag>(?=\\n|$)
        |\u0027(?<s>[^\u0027]*)\u0027
        |\"(?<d>(?:\\\\(?:.|\\n)|[^\"\\\\])*)\"";
      if .sh then " ; \(.a // .b | plain) ; "
      elif .esc then (if .esc == "\\\n" then " " elif .esc | test("\\w") then .esc[1:] else "_" end)
      elif .note then ""
      elif .tag then " \(.rest | plain)"
      elif .s then (if .s | test("\\s") then "TEXT" else .s end)
      else (.d // "" | gsub("\\\\(?:.|\n)"; "_"))
        | [scan("\\$\\(((?:[^()]|\\([^()]*\\))*)\\)|`([^`]*)`") | .[] | select(. != null)] as $runs
        | if $runs | length > 0 then "TEXT ; \($runs | map(plain) | join(" ; ")) ; "
          elif test("\\s") then "TEXT" else . end
      end; "x");
  def words: [scan("\\S+")];
  # Drops what may come before a command: keywords, wrappers with their
  # options, variables and redirections.
  def unwrap: if length == 0 then .
    elif .[0] == "mise" and (.[1] == "exec" or .[1] == "x") and index("--") then .[index("--") + 1:] | unwrap
    elif .[0] | test("^(-[suagICS]|[0-9]*[<>]+)$") then .[2:] | unwrap
    elif .[0] | test("^(\\w+=.*|if|then|elif|else|while|until|do|!|time|exec|command|env|xargs|nohup|nice|setsid|stdbuf|timeout|sudo|coproc|-.*|[0-9]*[<>].*|[0-9.]+[smhd]?)$")
      then .[1:] | unwrap
    else . end;
  def positional: if length == 0 then []
    elif .[0] | test("^(-R|--repo|--hostname)$") then .[2:] | positional
    elif .[0] | startswith("-") then .[1:] | positional
    else [.[0]] + (.[1:] | positional) end;
  # The command word of gh signoff, whose options may come before it.
  def after_options: if length == 0 then ""
    elif .[0] | test("^--(commit|url)$") then .[2:] | after_options
    elif .[0] | test("^(-f|--(commit|url)=.*)$") then .[1:] | after_options
    else .[0] end;
  (.tool_input.command // "") as $raw
  | $raw | plain
  | splits("[;&|(){}`\n]+") | words | unwrap | select(length > 0)
  | if .[0] | test("^((.*/)?(ba)?sh|source|\\.)$") then .[1:] | unwrap else . end | select(length > 0)
  | . as $w
  | if $w[0] == "cd" then "cd \($w[1] // "")"
    elif $w[0] | endswith("run-signoff.sh") then "signoff-script"
    elif $w[0] | endswith("merge-gate.sh") then select($w | index("--merge")) | "merge-script"
    elif ($w[0] | test("^(.*/)?fleet(-crew)?$")) then
      ($w | map(select(startswith("-") | not))) as $p
      | (if $p[0] | endswith("crew") then $p[1:] elif $p[1] == "crew" then $p[2:] else [] end)
      | select(.[0] | IN("new", "set", "offer", "setup")) | "crew"
    elif ($w[0] | test("^(.*/)?gh$") | not) or any($w[]; . == "--help" or . == "-h") then empty
    else ($w[1:] | positional) as $p
      | if $p[0] == "signoff" then
          select($w[($w | index("signoff")) + 1:] | after_options | test("^(status|check|contexts|completion|version|help|--version)$") | not) | "sign"
        elif ($p[0] == "pr" or $p[0] == "stack") and $p[1] == "merge" then select($w | index("--disable-auto") | not) | "merge"
        elif $p[0] == "api" then
          (select($raw | test("/statuses/")) | "sign"),
          (select($raw | test("/merges\\b|mergePullRequest|enablePullRequestAutoMerge|mergeBranch")
            or test("/pulls/[^/\\s]+/merge\\b") and test("(-X|--method)[ =]*[\"\u0027]?PUT"; "i")) | "merge")
        else empty end
    end' <<<"$input" 2>/dev/null) || exit 0
grep -qv '^cd ' <<<"$found" || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0

# A bot's session starts in its own folder, ~/.orca/bots/<name>, which holds
# the skills of its role. The SOUL.md of a crew's bot names its crew file,
# <crews>/<owner>/<repo>/crew.md.
bot=
for dir in "${CLAUDE_PROJECT_DIR:-}" "$cwd"; do
  case $dir in
    "$HOME"/.orca/bots/?*)
      name=${dir#"$HOME"/.orca/bots/}
      home=$HOME/.orca/bots/${name%%/*}
      ! grep -qsE 'fleet/crews/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/crew\.md' "$home/SOUL.md" || bot=$home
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
    # A project has a crew when the repository of one of its remotes does.
    while read -r repo; do
      [ ! -f "$HOME/.config/fleet/crews/$repo/crew.json" ] || crew=true
    done < <(git -C "$dir" config --get-regexp '^remote\..*\.url$' 2>/dev/null |
      sed -nE 's#/+$##; s#\.git$##; s#^.*[:/]([^/:]+/[^/:]+)$#\L\1#p')
  done < <(echo .; sed -n 's/^cd //p' <<<"$found")
  $crew || exit 0
fi

decide() {
  jq -nc --arg decision "$1" --arg reason "$2" '{hookSpecificOutput: {
    hookEventName: "PreToolUse", permissionDecision: $decision, permissionDecisionReason: $reason}}'
  exit 0
}
has() { grep -qx "$1" <<<"$found"; }

if has crew; then
  [ -z "$bot" ] || decide deny "Only the owner decides who is in a crew and what it may merge. Say in your chat what you would change and why."
  decide ask "This changes a bot crew: who is in it, what it may merge, or its bots. Go on only if the owner asked for it."
fi
if has sign || { has signoff-script && [ ! -f "$bot/skills/signoff/run-signoff.sh" ]; }; then
  decide deny "Only the crew's reviewer signs off a commit, with its signoff skill. Whoever built a change never signs it. Report what you tested on the item and let the lead ask the reviewer for a verdict."
elif has merge || { has merge-script && [ ! -f "$bot/skills/merge-check/merge-gate.sh" ]; }; then
  [ -z "$bot" ] || decide deny "Bots merge only through the lead's merge-check skill (merge-gate.sh), which checks the reviewer's verdict and sign-off. If you are not the lead, hand the item back to it. A merge outside that is the owner's to do."
  decide ask "This project has a bot crew: only its lead merges, or the owner. Go on only if the owner asked for this merge."
fi
