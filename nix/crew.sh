# fleet crew - keeps the crews of Orca bots on this machine (docs/bots.md).
# A crew is a folder, ~/.config/fleet/crews/<owner>/<repo>, with its plan
# (crew.json) and rules (crew.md). This command is what writes it.
# Packaged by the Nix module with writeShellApplication; `fleet crew` runs it.

usage() {
  cat <<'TXT'
fleet crew - the crews of Orca bots that work on your projects.

Usage: fleet crew <command> [--json]

  roles             list the roles a crew can have
  list              list the crews on this machine
  show <crew>       show a crew's plan, and which of its bots exist in Orca
  check [<crew>]    look for problems: unknown roles, bots missing in Orca,
                    rules older than fleet's; every crew without a name.
                    Exit code 1 if there are any
  new <owner/repo> --project <name> --bots <role>[=<name>],...
                    create a crew
                    [--merge peer-review|low-risk|all]  default: low-risk
                    [--tools <tool>,...]  services its bots may read
                    [--checkout <path>]   default: the one Orca has
                    [--dry-run]           show it and write nothing
                    With no option at all, in a terminal, it asks you instead
  offer <crew>      ask the Recruiter bot to offer you the crew's bots that
                    don't exist yet; only works in a terminal inside Orca
  set <crew>        change a crew
                    [--add <role>[=<name>],...] [--remove <role or name>,...]
                    [--rename <name>=<new name>] [--merge <level>]
                    [--tools <tool>,... or none] [--checkout <path>]
                    [--dry-run]
                    With no option, write its rules again from fleet's

<crew> is its project's name or its repository. Nothing here creates, changes
or deletes a bot in Orca: the Recruiter offers the bots, you create them.
Results go to standard output, problems and warnings to standard error.
TXT
}

LIB=${FLEET_BOTS:-$HOME/.config/fleet/bots}
CREWS=$HOME/.config/fleet/crews
JSON=false
ASKING=false # in the wizard

fail() { echo "fleet crew: $*" >&2; exit 1; }
misuse() { echo "fleet crew: $* (see fleet crew help)" >&2; exit 2; }

# Every role of the library, as one array.
library() {
  [ -d "$LIB/roles" ] || fail "no role library at $LIB (has fleet's setup run?)"
  jq -s 'map({role, title, summary, tools: (.tools // {} | keys),
    purpose: (.purpose | gsub(" *\\(\\{\\{repo\\}\\}\\)"; "") | gsub("\\{\\{project\\}\\}"; "the project"))})' "$LIB"/roles/*/role.json
}

# Reads every crew plan: PLANS is an array of those that make sense, BROKEN the
# files of the others, one per line. A missing merge level means peer-review.
PLANS='[]' BROKEN=
load() {
  local file plan
  PLANS='[]' BROKEN=
  for file in "$CREWS"/*/*/crew.json; do
    [ -e "$file" ] || continue
    if plan=$(jq -ce 'select(([.project, .repo] | all(type == "string")) and (.bots | type == "array")
        and all(.bots[]; (.role | type == "string") and (.name | type == "string")))
        | .merge //= "peer-review"' "$file" 2>/dev/null); then
      PLANS=$(jq -c --argjson plan "$plan" '. + [$plan]' <<<"$PLANS")
    else
      BROKEN+=$file$'\n'
    fi
  done
}

# The names of the bots Orca has, as an array, or null if Orca can't say.
orca_bots() {
  { timeout 20 orca bot list --json 2>/dev/null || true; } |
    jq -cs 'if .[0].ok == true then [.[0].result.bots[].name] else null end' 2>/dev/null || echo null
}

folder() { local repo=$1; echo "$CREWS/${repo,,}"; }

# find <crew>: sets PLAN to the plan of the crew with that project or repository.
find_crew() {
  local found
  found=$(jq -c --arg q "$1" '($q | ascii_downcase) as $q
    | map(select([.project, .repo, (.repo | sub("^.*/"; ""))] | map(ascii_downcase) | index($q)))' <<<"$PLANS")
  case $(jq length <<<"$found") in
    0) fail "no crew '$1' (fleet crew list shows them)" ;;
    1) PLAN=$(jq '.[0]' <<<"$found") ;;
    *) fail "several crews match '$1', use one of: $(jq -r 'map(.repo) | join(", ")' <<<"$found")" ;;
  esac
}

# rules <plan>: the crew rules, filled in for that crew.
rules() {
  jq -Rrs --argjson plan "$1" --arg crew "$(folder "$(jq -r .repo <<<"$1")")" '
    gsub("\\{\\{project\\}\\}"; $plan.project) | gsub("\\{\\{repo\\}\\}"; $plan.repo)
    | gsub("\\{\\{checkout\\}\\}"; $plan.checkout // "") | gsub("\\{\\{crew\\}\\}"; $crew)
    | rtrimstr("\n")' "$LIB/CREW.md.tmpl"
}

# problems <plan> <library>: what is wrong with a plan, one per line.
problems() {
  jq -r --argjson lib "$2" --argjson others "$PLANS" '. as $plan
    | ($lib | map(.role)) as $roles
    | [.bots[]?.role] as $mine
    | (if (.project // "") | test("^[^\\s\"`$\\\\{}][^\"`$\\\\{}\\n]*$") | not then "the project needs a name, without quotes, braces, $ or backslashes" else empty end),
      (if (.repo // "") | test("^[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*$") | not then "the repository must be <owner>/<repo>, not \"\(.repo)\"" else empty end),
      (if .merge | IN("peer-review", "low-risk", "all") | not then "the merge level must be peer-review, low-risk or all, not \"\(.merge)\"" else empty end),
      (if $mine == [] then "a crew needs at least one bot" else empty end),
      (($mine - $roles | unique)[] | "there is no role \"\(.)\" (fleet crew roles lists them)"),
      (.bots[]? | select((.name // "") | test("^[^\\s\"`$\\\\{}=,][^\"`$\\\\{}=,\\n]*$") | not) | "\"\(.name)\" is not a name a bot can have"),
      ([.bots[]?.name | ascii_downcase] | group_by(.)[] | select(length > 1) | "two bots are named \"\(.[0])\": give one another name with <role>=<name>"),
      ($others[] | select((.repo | ascii_downcase) != ($plan.repo // "" | ascii_downcase)) | . as $other
        | (if (.project | ascii_downcase) == ($plan.project // "" | ascii_downcase) then "the crew of \(.repo) already uses the project name \"\(.project)\"" else empty end),
          (.bots[].name | select(ascii_downcase | IN($plan.bots[]?.name | ascii_downcase)) | "the crew of \($other.repo) already has a bot named \"\(.)\"")),
      ((.tools // [])[] | . as $tool | [$lib[] | select(.tools | index($tool)) | .role]
        | if . == [] then "no role knows the tool \"\($tool)\"" elif . - $mine == . then "no bot of this crew uses \($tool): add \(join(" or ")), or drop the tool" else empty end)
  ' <<<"$1" || return 1
  local checkout repo
  checkout=$(jq -r '.checkout // ""' <<<"$1")
  if [ -z "$checkout" ]; then echo "Orca has no checkout of this repository: add the project to Orca, or pass --checkout"
  elif ! git -C "$checkout" rev-parse --git-dir >/dev/null 2>&1; then echo "$checkout is not a git checkout"
  else
    repo=$(jq -r '.repo | ascii_downcase' <<<"$1")
    git -C "$checkout" config --get-regexp '^remote\..*\.url$' 2>/dev/null |
      sed -nE 's#/+$##; s#\.git$##; s#^.*[:/]([^/:]+/[^/:]+)$#\L\1#p' | grep -qxF "$repo" ||
      echo "$checkout is a checkout of another repository"
  fi
}

# warnings <plan>: what is allowed, but worth knowing.
warnings() {
  jq -r '[.bots[].role] as $r
    | (if $r | index("lead") | not then "without a lead, you hand out the work yourself" else empty end),
      (if ($r | index("builder")) and ($r | index("reviewer") | not) then "without a reviewer, no bot checks the builder'\''s work" else empty end),
      (if .merge != "peer-review" and ($r | index("lead") and index("reviewer") | not) then "only a crew with a lead and a reviewer merges anything, so every merge is yours" else empty end),
      (if $r | length > 9 then "\($r | length) bots is a big crew: nine or fewer is easier to follow" else empty end)' <<<"$1"
}

# show <plan> [<bots>]: prints a plan for a person, or with --json.
show() {
  local bots=${2:-null} dir
  dir=$(folder "$(jq -r .repo <<<"$1")")
  if $JSON; then
    jq --arg folder "$dir" --argjson have "$bots" --argjson warnings "$(warnings "$1" | jq -Rn '[inputs]')" '
      . + {folder: $folder, warnings: $warnings}
      | .bots |= map(.name as $n | . + {exists: (if $have == null then null else $have | index([$n]) != null end)})' <<<"$1"
    return
  fi
  jq -r --arg folder "$dir" --argjson have "$bots" '
    "\(.project) crew, \(.repo)",
    "  merge level  \(.merge)",
    "  tools        \(.tools // [] | if . == [] then "none" else join(", ") end)",
    (if .signoff then "  sign-off     \(.signoff)" else empty end),
    "  checkout     \(.checkout)",
    "  files        \($folder)",
    "  bots",
    (.bots[] | .name as $n | "    \(.name) (\(.role))"
      + (if $have == null then "" elif $have | index([$n]) then ", in Orca" else ", not created yet" end))' <<<"$1"
  warnings "$1" | sed 's/^/warning: /' >&2
}

# save <plan>: checks a plan, writes it with its rules, read-only, and shows it.
save() {
  local plan=$1 dry=$2 dir found tmp lib
  lib=$(library)
  found=$(problems "$plan" "$lib") || fail "could not check the plan"
  if [ -n "$found" ]; then
    jq -Rr '"fleet crew: " + .' <<<"$found" >&2
    exit 1
  fi
  dir=$(folder "$(jq -r .repo <<<"$plan")")
  if ! $dry; then
    # Read-only, so that no bot changes its own crew by mistake. Each step says
    # so when it fails, because errexit is off where a caller handles failure.
    if ! { mkdir -p "$dir" && chmod u+w "$dir" && tmp=$(mktemp -d "$dir/.new.XXXXXX"); }; then
      fail "could not write to $dir"
    fi
    if ! { jq . <<<"$plan" >"$tmp/crew.json" && rules "$plan" >"$tmp/crew.md" && chmod 444 "$tmp/crew.json" "$tmp/crew.md" &&
      mv -f "$tmp/crew.md" "$tmp/crew.json" "$dir/" && rmdir "$tmp" && chmod 555 "$dir"; }; then
      fail "could not write the crew to $dir"
    fi
    load
  fi
  show "$plan" "$(orca_bots)"
  ! $dry || $ASKING || echo "dry run: nothing was written" >&2
}

# bots <list> <project> <library>: <role>[=<name>],... as the plan's bots.
bots() {
  jq -cn --arg list "$1" --arg project "$2" --argjson lib "$3" '
    [$list | splits(",") | gsub("^\\s+|\\s+$"; "") | select(. != "")
      | capture("^(?<role>[^=]*)(=(?<name>.*))?$")
      | .role as $role | {role, name: (.name // "\($project) \(($lib[] | select(.role == $role) | .title) // $role)")}]'
}

tools() { jq -cn --arg list "$1" '[$list | splits(",") | gsub("\\s"; "") | select(. != "" and . != "none")] | unique'; }

# checkout_of <repo>: where Orca has it on this machine, or nothing.
checkout_of() {
  { timeout 20 orca repo list --json 2>/dev/null || true; } |
    jq -r --arg key "github.com/${1,,}" 'first(.result.repos[] | select((.gitRemoteIdentity.canonicalKey // "" | ascii_downcase) == $key) | .path) // empty' 2>/dev/null || true
}

new() {
  local repo="" project="" list="" merge=low-risk tools="" checkout="" dry=false lib
  while [ $# -gt 0 ]; do
    case $1 in
      --project | --bots | --merge | --tools | --checkout)
        [ $# -ge 2 ] || misuse "$1 needs a value"
        case $1 in
          --project) project=$2 ;;
          --bots) list+=",$2" ;;
          --merge) merge=$2 ;;
          --tools) tools+=",$2" ;;
          --checkout) checkout=$2 ;;
        esac
        shift 2 ;;
      --dry-run) dry=true; shift ;;
      -*) misuse "unknown option: $1" ;;
      *) [ -z "$repo" ] || misuse "unexpected argument: $1"; repo=$1; shift ;;
    esac
  done
  [ -n "$repo" ] || misuse "new needs a repository"
  [ -n "$project" ] || misuse "new needs --project"
  [ -n "$list" ] || misuse "new needs --bots"
  [[ $repo =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || misuse "the repository must be <owner>/<repo>, not '$repo'"
  [ ! -e "$(folder "$repo")/crew.json" ] || fail "$repo already has a crew: change it with fleet crew set"
  if [ -n "$checkout" ]; then checkout=$(realpath -m -- "$checkout"); else checkout=$(checkout_of "$repo"); fi
  lib=$(library)
  save "$(jq -n --arg project "$project" --arg repo "$repo" --arg checkout "$checkout" --arg merge "$merge" \
    --argjson tools "$(tools "$tools")" --argjson bots "$(bots "$list" "$project" "$lib")" \
    '{project: $project, repo: $repo, checkout: $checkout, merge: $merge, tools: $tools, bots: $bots}')" "$dry"
}

# recruiter: the name of the Recruiter bot, or nothing. It is the bot of no
# crew whose SOUL.md says that it staffs them with the bot-team skill.
recruiter() {
  local soul id name
  for soul in "$HOME"/.orca/bots/*/SOUL.md; do
    [ -f "$soul" ] || continue
    grep -q '^I staff crews of Orca bots' "$soul" || continue
    id=$(jq -r '.id // empty' "$(dirname "$soul")/bot.json" 2>/dev/null) || continue
    # A deleted bot's folder can stay behind: look on.
    name=$({ timeout 20 orca bot list --json 2>/dev/null || true; } |
      jq -r --arg id "$id" 'first(.result.bots[] | select(.id == $id) | .name) // empty' 2>/dev/null) || continue
    [ -z "$name" ] || { echo "$name"; return; }
  done
}

# offer <crew>: hands the crew to the Recruiter. Exit code 1 and what to do
# instead when it can't.
offer() {
  local repo project missing bot ask out
  [ $# = 1 ] || misuse "offer takes one crew"
  find_crew "$1"
  repo=$(jq -r .repo <<<"$PLAN") project=$(jq -r .project <<<"$PLAN")
  missing=$(orca_bots | jq -r --argjson plan "$PLAN" 'if . == null then "?" else . as $have | [$plan.bots[].name | select(IN($have[]) | not)] | length end')
  [ "$missing" != "?" ] || fail "Orca did not answer"
  if [ "$missing" = 0 ]; then
    if $JSON; then jq -n '{sent: false, reason: "every bot exists"}'; else echo "Every bot of the $project crew exists in Orca."; fi
    return
  fi
  ask="Use the bot-team skill to staff the $project crew. I made its plan with fleet crew, so don't propose it again: read it with 'fleet crew show $repo --json' and offer me each bot that does not exist yet."
  bot=$(recruiter)
  if [ -z "$bot" ]; then
    fail "there is no Recruiter bot yet. Create a bot in Orca and tell it to become the Recruiter with the bot-team skill. Then run: fleet crew offer $repo"
  fi
  if ! out=$(timeout 60 orca orchestration send --to "bot:$bot" --type handoff --subject "Staff the $project crew" --body "$ask" 2>&1); then
    fail "Orca did not take the message ($(tail -n 1 <<<"$out" | cut -c1-200)). Send it to $bot yourself, in its chat: $ask"
  fi
  if $JSON; then jq -n --arg bot "$bot" '{sent: true, to: $bot}'
  else echo "Asked $bot. In its chat, press Create bot on each card, then tell it they are created."; fi
}

# The wizard: `fleet crew new` in a terminal, with no option.

# pick <header> <option>...: one of the options.
pick() { local header=$1; shift; gum choose --height 12 --header "$header" -- "$@"; }

# picks <header> <options> <selected>: any of them, both as lines.
picks() {
  local options args=()
  mapfile -t options <<<"$2"
  # gum separates the selected ones with commas, so escape theirs.
  [ -z "$3" ] || args=(--selected "$(paste -sd, <<<"${3//,/\\,}")")
  gum choose --no-limit --height 20 --header "$1" "${args[@]}" -- "${options[@]}"
}

wizard() {
  local lib guide repos line repo checkout project start roles="" using="" labels chosen tools known merge=low-risk answer args
  ASKING=true
  lib=$(library)
  guide=$(jq -c . "$LIB/wizard.json")
  stop() { echo "Nothing was created." >&2; exit 130; }

  repos=$({ timeout 20 orca repo list --json 2>/dev/null || true; } | jq -c --argjson plans "$PLANS" '
    [$plans[].repo | ascii_downcase] as $taken
    | [.result.repos[] | (.gitRemoteIdentity.canonicalKey // "") as $key
      | select(($key | startswith("github.com/")) and (.hiddenAt == null))
      | {repo: ($key | ltrimstr("github.com/")), name: .displayName, path}
      | select(.repo | ascii_downcase | IN($taken[]) | not)
      | .label = "\(.name)  \(.repo)"]' 2>/dev/null) || repos='[]'
  [ -n "$repos" ] && [ "$repos" != '[]' ] || fail "Orca has no GitHub project without a crew. Add one in Orca first (fleet crew list shows the crews)"
  mapfile -t labels < <(jq -r '.[].label' <<<"$repos")
  line=$(pick "Which project gets a crew?" "${labels[@]}") || stop
  repo=$(jq -r --arg l "$line" 'first(.[] | select(.label == $l)) | .repo' <<<"$repos")
  checkout=$(jq -r --arg l "$line" 'first(.[] | select(.label == $l)) | .path' <<<"$repos")
  project=$(gum input --header "Its short name. Every bot's name starts with it" --value "$(jq -r --arg l "$line" 'first(.[] | select(.label == $l)) | .name' <<<"$repos")") || stop

  mapfile -t labels < <(jq -r '.starters[] | "\(.name): \(.about)"' <<<"$guide")
  start=$(pick "What are you working on? You can change the bots next" "${labels[@]}") || stop
  roles=$(jq -r --arg l "$start" '.starters[] | select("\(.name): \(.about)" == $l) | .roles[]' <<<"$guide")

  while true; do
    # One line per role: its title in a column, then what it does.
    chosen=$(jq -r --argjson guide "$guide" --arg roles "$roles" '
      ($roles | split("\n")) as $on | INDEX(.role) as $by
      | ($guide.order + (map(.role) - $guide.order))[] | $by[.] | select(. != null)
      | [(.role | IN($on[]) | tostring), .role, .title + (" " * (19 - (.title | length))) + .summary] | @tsv' <<<"$lib")
    line=$(picks "Which bots? Space to add or remove, Enter to go on" "$(cut -f3 <<<"$chosen")" "$(sed -n 's/^true\t[^\t]*\t//p' <<<"$chosen")") || stop
    roles=$(jq -rn --arg all "$chosen" --arg on "$line" '($on | split("\n")) as $on | $all | split("\n")[] | split("\t") | select(.[2] | IN($on[])) | .[1]')
    [ -n "$roles" ] || { echo "Pick at least one bot." >&2; continue; }

    tools=
    known=$(jq -r --argjson guide "$guide" --arg roles "$roles" '
      ($roles | split("\n")) as $on | [.[] | select(.role | IN($on[])) | .tools[]] | unique[] | "\(.)\t\($guide.tools[.] // .)"' <<<"$lib")
    if [ -n "$known" ]; then
      using=$(picks "Which does the project already use? Enter for none" "$(cut -f2 <<<"$known")" "$using") || stop
      tools=$(jq -rn --arg all "$known" --arg on "$using" '($on | split("\n")) as $on | [$all | split("\n")[] | split("\t") | select(.[1] | IN($on[])) | .[0]] | join(",")')
    fi

    merge=$(pick "What may the crew merge without asking you?" \
      "low-risk: docs, tests and small tested fixes" \
      "peer-review: nothing, a person merges everything" \
      "all: whatever passes its checks and review") || stop
    merge=${merge%%:*}

    args=("$repo" --project "$project" --checkout "$checkout" --bots "$(paste -sd, <<<"$roles")" --merge "$merge" --tools "$tools")
    echo >&2
    # A subshell, because a plan with problems ends it.
    if (new "${args[@]}" --dry-run) >&2; then
      answer=$(pick "Create this crew?" "Create it" "Change it" "Cancel") || stop
    else
      answer=$(pick "This crew can't be created yet" "Change it" "Cancel") || stop
      [ "$answer" != "Change it" ] || project=$(gum input --header "Its short name. Every bot's name starts with it" --value "$project") || stop
    fi
    case $answer in
      "Create it") break ;;
      Cancel) stop ;;
    esac
  done
  if ! line=$(new "${args[@]}" 2>&1); then
    echo "$line" >&2
    fail "the crew was not created"
  fi
  load
  echo "Created the $project crew. Its bots don't exist in Orca until you press Create bot on each one's card." >&2
  if gum confirm --default=yes "Ask the Recruiter to show you the cards now?"; then
    (offer "$repo") || exit 1
  else
    echo "When you want them: fleet crew offer $repo" >&2
  fi
}

change() {
  local name="" dry=false lib plan value
  [ $# -gt 0 ] || misuse "set needs a crew"
  [[ $1 != -* ]] || misuse "set needs a crew before its options"
  name=$1; shift
  find_crew "$name"
  plan=$PLAN lib=$(library)
  while [ $# -gt 0 ]; do
    case $1 in
      --dry-run) dry=true; shift; continue ;;
      --add | --remove | --rename | --merge | --tools | --checkout) [ $# -ge 2 ] || misuse "$1 needs a value" ;;
      -*) misuse "unknown option: $1" ;;
      *) misuse "unexpected argument: $1" ;;
    esac
    value=$2
    case $1 in
      --add) plan=$(jq --argjson more "$(bots "$value" "$(jq -r .project <<<"$plan")" "$lib")" '.bots += $more' <<<"$plan") ;;
      --remove)
        while IFS= read -r one; do
          case $(jq --arg q "${one,,}" '[.bots[] | select((.name | ascii_downcase) == $q or .role == $q)] | length' <<<"$plan") in
            0) fail "this crew has no bot '$one'" ;;
            1) plan=$(jq --arg q "${one,,}" '.bots |= map(select((.name | ascii_downcase) != $q and .role != $q))' <<<"$plan") ;;
            *) fail "several bots have the role '$one': name the one to remove" ;;
          esac
        done < <(jq -rn --arg list "$value" '$list | splits(",") | gsub("^\\s+|\\s+$"; "") | select(. != "")') ;;
      --rename)
        [[ $value == *=* ]] || misuse "--rename takes <name>=<new name>"
        jq -e --arg q "${value%%=*}" 'any(.bots[]; .name == $q)' <<<"$plan" >/dev/null || fail "this crew has no bot named '${value%%=*}'"
        plan=$(jq --arg q "${value%%=*}" --arg to "${value#*=}" '.bots |= map(if .name == $q then .name = $to else . end)' <<<"$plan") ;;
      --merge) plan=$(jq --arg v "$value" '.merge = $v' <<<"$plan") ;;
      --tools) plan=$(jq --argjson v "$(tools "$value")" '.tools = $v' <<<"$plan") ;;
      --checkout) plan=$(jq --arg v "$(realpath -m -- "$value")" '.checkout = $v' <<<"$plan") ;;
    esac
    shift 2
  done
  save "$plan" "$dry"
}

check() {
  local all have lib plan found name result='[]'
  lib=$(library)
  have=$(orca_bots)
  if [ $# -gt 0 ]; then find_crew "$1"; all=$(jq -c . <<<"$PLAN")
  else
    all=$(jq -c '.[]' <<<"$PLANS")
    result=$(jq -Rn --arg crews "$CREWS/" '[inputs | select(. != "")
      | {repo: (ltrimstr($crews) | rtrimstr("/crew.json")), problems: ["\(.) is not a valid crew plan"]}]' <<<"$BROKEN")
  fi
  while IFS= read -r plan; do
    [ -n "$plan" ] || continue
    name=$(jq -r .repo <<<"$plan")
    found=$(
      problems "$plan" "$lib" || echo "could not check the plan"
      [ "$(cat "$(folder "$name")/crew.md" 2>/dev/null)" = "$(rules "$plan")" ] ||
        echo "crew.md differs from fleet's rules: write it again with fleet crew set $name"
      if [ "$have" = null ]; then echo "Orca did not answer, so its bots were not checked"
      else jq -r --argjson have "$have" '.bots[].name | select(IN($have[]) | not) | "\(.) does not exist in Orca"' <<<"$plan"; fi
    )
    result=$(jq --arg repo "$name" --arg found "$found" '. + [{repo: $repo, problems: ($found | split("\n") | map(select(. != "")))}]' <<<"$result")
  done <<<"$all"
  if $JSON; then jq . <<<"$result"
  else jq -r 'if . == [] then "no crews on this machine" else .[] | if .problems == [] then "\(.repo): ok" else "\(.repo):", (.problems[] | "  \(.)") end end' <<<"$result"; fi
  jq -e 'all(.[]; .problems == [])' <<<"$result" >/dev/null
}

[ "$(id -u)" -ne 0 ] || fail "run it as the context's user, not as root"
args=()
for arg in "$@"; do
  if [ "$arg" = --json ]; then JSON=true; else args+=("$arg"); fi
done
set -- "${args[@]}"
command=${1:-help}
[ $# -eq 0 ] || shift
for arg in "$@"; do
  case $arg in -h | --help) usage; exit ;; esac
done
load
while IFS= read -r file; do
  [ -z "$file" ] || [ "$command" = check ] || echo "warning: $file is not a valid crew plan, so it is ignored" >&2
done <<<"$BROKEN"
case $command in
  help | -h | --help) usage ;;
  roles)
    [ $# = 0 ] || misuse "roles takes no argument"
    if $JSON; then library; else library | jq -r '.[] | "\(.role)\n    \(.purpose)"'; fi ;;
  list)
    [ $# = 0 ] || misuse "list takes no argument"
    if $JSON; then jq . <<<"$PLANS"
    else jq -r 'if . == [] then "no crews on this machine" else .[] | "\(.project)  \(.repo)  \(.bots | length) bots, merge level \(.merge)" end' <<<"$PLANS"; fi ;;
  show)
    [ $# = 1 ] || misuse "show takes one crew"
    find_crew "$1"; show "$PLAN" "$(orca_bots)" ;;
  check) [ $# -le 1 ] || misuse "check takes one crew at most"; check "$@" ;;
  new)
    if [ $# = 0 ] && ! $JSON && [ -t 0 ] && [ -t 2 ]; then wizard; else new "$@"; fi ;;
  offer) offer "$@" ;;
  set) change "$@" ;;
  *) misuse "unknown command: $command" ;;
esac
