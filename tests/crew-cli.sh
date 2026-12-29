#!/usr/bin/env bash
# Runs `fleet crew` (nix/crew.sh) in a scratch home, against a fake orca.
#
#   tests/crew-cli.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
export HOME=$work/home FLEET_BOTS=$root/homes/bots FAKE=$work/fake
export PATH=$work/bin:$PATH
crews=$HOME/.config/fleet/crews
mkdir -p "$HOME" "$FAKE" "$work/bin"
# clone <folder> <repository>: a checkout of it.
clone() { git init -q "$work/$1"; git -C "$work/$1" remote add origin "git@github.com:$2.git"; }
clone app Me/App
clone moved me/other
git -C "$work/moved" remote add upstream https://github.com/me/app
cat >"$work/bin/orca" <<'ORCA'
#!/usr/bin/env bash
[ ! -e "$FAKE/down" ] || exit 1
case "$*" in
  "bot list --json") cat "$FAKE/bots" ;;
  "repo list --json") cat "$FAKE/repos" ;;
  "orchestration send "*) [ ! -e "$FAKE/refuse" ] || { echo "error: no_active_sender_terminal" >&2; exit 1; }; printf '%s\n' "$@" >"$FAKE/sent" ;;
  "automations list --json") cat "$FAKE/automations" ;;
  "bot tools --bot "*) cat "$FAKE/tools" ;;
  "bot set "* | "bot look-around set "* | "automations create "* | "bot tools add "*)
    [ ! -e "$FAKE/refuse" ] || { echo "error: not connected" >&2; exit 1; }
    printf '%s|' "$@" >>"$FAKE/calls"; echo >>"$FAKE/calls" ;;
  *) echo "fake orca: $*" >&2; exit 1 ;;
esac
ORCA
# Answers with the next line of the script: "a|b" picks options that start
# with a and b, "" takes what is selected or typed already, "^C" cancels.
cat >"$work/bin/gum" <<'GUM'
#!/usr/bin/env bash
answer=$(head -1 "$FAKE/answers")
sed -i 1d "$FAKE/answers"
echo "$*" >>"$FAKE/asked"
[ "$answer" != "^C" ] || exit 130
[ "$1" != confirm ] || { [ "$answer" = yes ]; exit; }
value= selected= options=()
while [ $# -gt 0 ]; do
  case $1 in
    --value) value=$2; shift ;;
    --selected) selected=$2; shift ;;
    --) shift; options=("$@"); break ;;
  esac
  shift
done
if [ ${#options[@]} = 0 ]; then echo "${answer:-$value}"; exit; fi
if [ -z "$answer" ]; then sed 's/\\,/\x01/g; s/,/\n/g; s/\x01/,/g' <<<"$selected"; exit; fi
IFS='|' read -ra wanted <<<"$answer"
for one in "${wanted[@]}"; do
  printf '%s\n' "${options[@]}" | grep -m1 "^$one" || { echo "no option $one" >&2; exit 1; }
done
GUM
chmod +x "$work/bin/gum"
chmod +x "$work/bin/orca"
echo '{"ok":true,"result":{"bots":[{"name":"App Lead"}]}}' >"$FAKE/bots"
jq -n --arg path "$work/app" '{ok: true, result: {repos: [{path: "/x"}, {path: $path, gitRemoteIdentity: {canonicalKey: "github.com/me/app"}}]}}' >"$FAKE/repos"

failed=0 count=0 out=
crew() { bash -euo pipefail "$root/nix/crew.sh" "$@"; }
# run <exit code> <arguments...>: leaves the output, warnings included, in out.
run() {
  local want=$1 code=0
  shift
  out=$(crew "$@" 2>&1) || code=$?
  count=$((count + 1))
  [ "$code" = "$want" ] || { echo "expected exit $want, got $code from: crew $*"; echo "$out"; failed=1; }
}
says() { count=$((count + 1)); [[ $out == *"$1"* ]] || { echo "expected '$1' in: $out"; failed=1; }; }
# plan <jq test>: about the plan of me/app.
plan() { count=$((count + 1)); jq -e "$1" "$crews/me/app/crew.json" >/dev/null || { echo "not true of the plan: $1"; failed=1; }; }
check() { count=$((count + 1)); "$@" || { echo "failed: $*"; failed=1; }; }

run 0 help
run 0
run 2 nonsense
run 0 list
says "no crews on this machine"
run 0 check
run 0 roles
says "security-reviewer"
check test "$(crew roles --json | jq length)" = "$(ls "$FLEET_BOTS/roles" | wc -l)"
check test -z "$(crew roles --json | grep '{{')"

# Creating one: nothing on a dry run, then two read-only files.
new=(new Me/App --project App --bots "lead, builder,reviewer")
run 0 "${new[@]}" --dry-run
says "App Builder (builder)"
check test ! -e "$crews"
run 0 "${new[@]}"
says "App Lead (lead), in Orca"
says "App Builder (builder), not created yet"
plan '.project == "App" and .repo == "Me/App" and .merge == "low-risk" and .tools == [] and (.bots | map(.role)) == ["lead", "builder", "reviewer"]'
plan ".checkout == \"$work/app\""
check test "$(stat -c %a "$crews/me/app" "$crews/me/app/crew.json" "$crews/me/app/crew.md" | tr '\n' ' ')" = "555 444 444 "
check test -z "$(grep '{{' "$crews/me/app/crew.md")"
check grep -qF "$crews/me/app/crew.json" "$crews/me/app/crew.md"
check test "$(ls -A "$crews/me/app" | wc -l)" = 2
run 1 "${new[@]}"
says "already has a crew"

# What a plan may not say, each problem named.
bad() { local why=$1; shift; run 1 new me/other --checkout "$work/moved" --dry-run "$@"; says "$why"; }
bad 'no role "boss"' --project Other --bots lead,boss
bad "merge level must be" --project Other --bots lead --merge yolo
bad "already uses the project name" --project app --bots operator
bad 'already has a bot named "App Lead"' --project Other --bots "lead=app lead"
bad "two bots are named" --project Other --bots builder,builder
bad 'no role knows the tool "foo"' --project Other --bots lead --tools foo
bad "add operator, or drop" --project Other --bots lead --tools grafana
bad "at least one bot" --project Other --bots ,
bad "the project needs a name" --project 'a"b' --bots lead
bad "is not a name a bot can have" --project Other --bots 'lead=$(x)'
run 1 new me/other --project Other --bots lead
says "Orca has no checkout"
run 1 new me/other --project Other --bots lead --checkout "$work"
says "is not a git checkout"
run 1 new me/other --project Other --bots lead --checkout "$work/app"
says "is a checkout of another repository"
# The matching remote comes first, and the rest is far more than a pipe holds.
git init -q "$work/remotes"
awk 'BEGIN { print "[remote \"origin\"]\n\turl = git@github.com:me/other.git"
  for (i = 0; i < 20000; i++) printf "[remote \"r%d\"]\n\turl = https://github.com/someone/fork-%d\n", i, i }' >>"$work/remotes/.git/config"
run 0 new me/other --project Other --bots lead --checkout "$work/remotes" --dry-run
run 2 new me/other --bots lead
run 2 new ../x --project X --bots lead
run 2 new me/other --project
run 2 new me/other --project Other --bots lead --yes

# JSON on standard output, warnings apart.
check test "$(crew new me/other --project Other --bots builder --checkout "$work/moved" --dry-run --json 2>/dev/null | jq -r '.warnings | length')" = 3
check test "$(crew show app --json | jq -c '.bots | map(.exists)')" = "[true,false,false]"
touch "$FAKE/down"
check test "$(crew show me/app --json | jq -c '.bots | map(.exists)')" = "[null,null,null]"
run 1 check app
says "Orca did not answer"
rm "$FAKE/down"

# Changing one, by project, repository or its short name.
run 0 set me/app --add "builder=App Web Builder,operator" --tools grafana --merge all
plan '.merge == "all" and .tools == ["grafana"] and (.bots | length) == 5'
run 1 set App --remove builder
says "several bots have the role"
run 1 set App --remove operator
says "no bot of this crew uses grafana"
plan '(.bots | length) == 5'
run 0 set app --remove "operator,app web builder" --tools none --rename "App Builder=App Maker" --checkout "$work/moved"
plan ".tools == [] and (.bots | map(.name)) == [\"App Lead\", \"App Maker\", \"App Reviewer\"] and .checkout == \"$work/moved\""
check grep -qF "$work/moved" "$crews/me/app/crew.md"
run 1 set app --rename "Nobody=X"
run 1 set app --remove designer
run 1 set nope --merge all
run 2 set --merge all
run 2 set app --merge
# A field this command has no option for stays.
chmod u+w "$crews/me/app" "$crews/me/app/crew.json"
jq '.signoff = "signoff"' "$crews/me/app/crew.json" >"$work/plan" && cp "$work/plan" "$crews/me/app/crew.json"
run 0 set app --merge low-risk
plan '.signoff == "signoff" and .merge == "low-risk"'

# A plan someone broke is named, and hides no problem of another crew.
mkdir -p "$crews/me/broken"
for broken in '{oops' '{"project":"B","repo":"me/broken","bots":[{"role":"lead"}]}'; do
  echo "$broken" >"$crews/me/broken/crew.json"
  run 1 check
  says "me/broken/crew.json is not a valid crew plan"
  run 1 set app --tools foo
  says 'no role knows the tool "foo"'
  run 0 list
  says "it is ignored"
done
rm -r "$crews/me/broken"
FLEET_BOTS=$work/none run 1 check
says "no role library"
if [ "$(id -u)" != 0 ]; then
  mkdir "$crews/locked" && chmod 555 "$crews/locked"
  run 1 new locked/x --project X --bots operator --checkout "$work/x"
  clone x locked/x
  run 1 new locked/x --project X --bots operator --checkout "$work/x"
  says "could not write to"
  chmod 755 "$crews/locked" && rmdir "$crews/locked"
fi

# check finds bots Orca lacks and rules that are not fleet's any more.
run 1 check app
says "App Maker does not exist in Orca"
echo '{"ok":true,"result":{"bots":[{"name":"App Lead"},{"name":"App Maker"},{"name":"App Reviewer"}]}}' >"$FAKE/bots"
run 0 check
says "Me/App: ok"
chmod u+w "$crews/me/app/crew.md"
echo more >>"$crews/me/app/crew.md"
run 1 check
says "crew.md differs"
run 0 set app
run 0 check
check test "$(crew check --json | jq -c .)" = '[{"repo":"Me/App","problems":[]}]'
run 0 list
says "App  Me/App  3 bots"

# offer hands the crew to the Recruiter, and says what to do when it can't.
run 0 offer app
says "Every bot of the App crew exists"
echo '{"ok":true,"result":{"bots":[{"id":"r1","name":"Rec"},{"id":"a1","name":"App Lead"}]}}' >"$FAKE/bots"
run 1 offer app
says "there is no Recruiter"
mkdir -p "$HOME/.orca/bots/rec" "$HOME/.orca/bots/lead"
echo '{"id":"r1"}' >"$HOME/.orca/bots/rec/bot.json"
echo '{"id":"a1"}' >"$HOME/.orca/bots/lead/bot.json"
# The folder of a Recruiter that Orca no longer has.
mkdir "$HOME/.orca/bots/old"
echo '{"id":"gone"}' >"$HOME/.orca/bots/old/bot.json"
sed 's/{{name}}/Old/' "$FLEET_BOTS/recruiter/SOUL.md" >"$HOME/.orca/bots/old/SOUL.md"
echo "I ask the Recruiter, which uses the bot-team skill" >"$HOME/.orca/bots/lead/SOUL.md"
sed 's/{{name}}/Rec/' "$FLEET_BOTS/recruiter/SOUL.md" >"$HOME/.orca/bots/rec/SOUL.md"
run 0 offer app
says "Asked Rec"
check grep -qx "bot:Rec" "$FAKE/sent"
check grep -qF "fleet crew show Me/App --json" "$FAKE/sent"
touch "$FAKE/refuse"
run 1 offer app
says "no_active_sender_terminal"
says "Send it to Rec yourself"
rm "$FAKE/refuse" "$FAKE/sent"

# The wizard, in a terminal: wizard <exit code> <answer>...
wizard() {
  local want=$1 code=0
  shift
  : >"$FAKE/answers"
  [ $# = 0 ] || printf '%s\n' "$@" >"$FAKE/answers"
  : >"$FAKE/asked"
  out=$(script -qec "bash -euo pipefail '$root/nix/crew.sh' new" /dev/null </dev/null 2>&1) || code=$?
  count=$((count + 1))
  [ "$code" = "$want" ] && [ ! -s "$FAKE/answers" ] || { echo "wizard: expected exit $want, got $code, answers left: $(cat "$FAKE/answers")"; echo "$out"; failed=1; }
}
run 2 new </dev/null
clone site me/site
jq -n --arg app "$work/app" --arg site "$work/site" '{ok: true, result: {repos: [
  {displayName: "App", path: $app, gitRemoteIdentity: {canonicalKey: "github.com/me/app"}},
  {displayName: "Old", path: $app, hiddenAt: 1, gitRemoteIdentity: {canonicalKey: "github.com/me/old"}},
  {displayName: "Local", path: $app},
  {displayName: "Site", path: $site, gitRemoteIdentity: {canonicalKey: "github.com/me/site"}}]}}' >"$FAKE/repos"
wizard 130 "^C"
says "Nothing was created"
wizard 130 Site "" Website "" low-risk Cancel
if [ "$(id -u)" != 0 ]; then
  chmod 555 "$crews/me"
  wizard 1 Site "" Website "" low-risk "Create it"
  says "could not write to"
  says "the crew was not created"
  chmod 755 "$crews/me"
fi
check test ! -e "$crews/me/site"
# The offered roles as they are, no tools, no message.
wizard 0 Site "" Website "" low-risk "Create it" no
check test "$(jq -c '[.project, .repo, .merge, .tools, (.bots | map(.role))]' "$crews/me/site/crew.json")" = \
  '["Site","me/site","low-risk",[],["lead","designer","design-reviewer","builder","reviewer","writer"]]'
check test ! -e "$FAKE/sent"
check test -z "$(grep -E 'me/(old|app)' "$FAKE/asked")"
chmod -R u+w "$crews/me/site" && rm -r "$crews/me/site"
# Another name, a name taken, a change of mind, tools and the message.
wizard 0 Site app Product "Lead|Operator" Grafana all "Change it" "My Site" "Lead|Analyst|Operator" "Grafana|PostHog" peer-review "Change it" "" "" peer-review "Create it" yes
says "already uses the project name"
says "Asked Rec"
check grep -qF "fleet crew show me/site --json" "$FAKE/sent"
check test "$(jq -c '[.project, .merge, .tools, (.bots | map(.name))]' "$crews/me/site/crew.json")" = \
  '["My Site","peer-review",["grafana","posthog"],["My Site Lead","My Site Analyst","My Site Operator"]]'
wizard 1
says "no GitHub project without a crew"

# setup: a new bot gets everything its role says, with its automations off.
echo '{"ok":true,"result":{"bots":[{"id":"a1","name":"App Lead","agent":"claude"},{"id":"s1","name":"My Site Analyst","agent":"codex"}]}}' >"$FAKE/bots"
echo '{"ok":true,"result":{"automations":[{"name":"Work round","bot":{"botId":"other"}},{"name":"x"}]}}' >"$FAKE/automations"
echo '{"ok":true,"result":{"own":[],"inherited":[]}}' >"$FAKE/tools"
lead=$HOME/.orca/bots/lead
mkdir -p "$lead/memory" "$lead/skills/old"
echo mine >"$lead/memory/note.md"
echo old >"$lead/skills/old/SKILL.md"
run 1 setup "App Boss"
says "no crew has a bot named"
run 1 setup "App Maker"
says "does not exist in Orca yet"
run 2 setup
run 0 setup "App Lead" --dry-run
says "+# App Lead"
says "Connect GitHub"
check test ! -e "$FAKE/calls"
check test -e "$lead/skills/old"
# Orca refuses at first: the next run still sets what a first one does.
touch "$FAKE/refuse"
run 1 setup "App Lead"
says "SOUL.md and skills: not written"
check test -e "$lead/skills/old"
rm "$FAKE/refuse"
run 0 setup "App Lead"
says "added the automation 'Work round', off"
check grep -qF "$crews/me/app/crew.md" "$lead/SOUL.md"
check test -z "$(grep '{{' "$lead/SOUL.md")"
check diff -r "$FLEET_BOTS/roles/lead/skills" "$lead/skills"
check test -w "$lead/skills/crew-round/SKILL.md"
check grep -qx mine "$lead/memory/note.md"
check test "$(cat "$HOME"/.local/state/fleet/crew-setup/lead-*/skills/old/SKILL.md)" = old
check grep -qxF "bot|look-around|set|--bot|App Lead|--on|" "$FAKE/calls"
check grep -qF -- "--on|github.issue_opened in=Me/App|" "$FAKE/calls"
check grep -qF -- "--trigger|weekly|--time|15:00|--day|5|" "$FAKE/calls"
check test "$(grep -c '^automations' "$FAKE/calls")" = 5
check test "$(grep '^automations' "$FAKE/calls" | grep -c -- '--runs-in|new|--results-to|chat|--disabled|')" = 5
# Again, it only adds what is missing and leaves its settings alone.
rm "$FAKE/calls"
jq -n --slurpfile role "$FLEET_BOTS/roles/lead/role.json" '{ok: true, result: {automations: [$role[0].automations[1:][] | {name, bot: {botId: "a1"}}]}}' >"$FAKE/automations"
run 0 setup "App Lead"
check test "$(wc -l <"$FAKE/calls")" = 1
check grep -q "Work round" "$FAKE/calls"
jq '.result.automations += [{name: "Work round", bot: {botId: "a1"}}]' "$FAKE/automations" >"$work/list" && cp "$work/list" "$FAKE/automations"
run 0 setup "App Lead"
says "nothing to change"
# A tool of the plan brings its MCP server, one it dropped leaves a note, and
# what Orca refuses is reported.
mkdir "$HOME/.orca/bots/site"
echo '{"id":"s1"}' >"$HOME/.orca/bots/site/bot.json"
run 0 setup "My Site Analyst"
check grep -qF "bot|tools|add|https://mcp.posthog.com/mcp?readonly=true|--name|posthog|--bot|My Site Analyst|" "$FAKE/calls"
says "it runs on codex"
says 'connect posthog --bot "My Site Analyst"'
echo '{"ok":true,"result":{"own":[{"name":"posthog"}]}}' >"$FAKE/tools"
run 0 set "my site" --tools grafana
check test "$(crew setup "My Site Analyst" --json | jq -r '.notes | map(select(contains("tools rm posthog"))) | length')" = 1
# With an efficiency analyst, the lead's learn pass stays off.
learn() { crew setup "App Lead" --dry-run --json | jq '.ownerSteps | map(select(contains("Learn pass"))) | length'; }
check test "$(learn)" = 0
run 0 set app --add efficiency-analyst
check test "$(learn)" = 1
# The owner's confirmation. Every role has a line that keeps a bot read-only
# until its owner confirms it, and a confirmed bot may have taken it out. Setup
# leaves it out then, and only then. The bots so far were set up and kept it.
trial='until my owner confirms my setup in this chat. Until then I only read and report.'
soul=$lead/SOUL.md
# How often the line is in the bot's SOUL.md, and in what a dry run prints.
lines_in_soul() { grep -cF "$trial" "$soul" || true; }
silent() { count=$((count + 1)); [[ $out != *"$1"* ]] || { echo "did not expect '$1' in: $out"; failed=1; }; }
edit() { sed "$@" "$soul" >"$work/soul" && cp "$work/soul" "$soul"; }
check test "$(lines_in_soul)" = 1
run 0 setup "App Lead"
says "nothing to change"
silent "confirm"
# Without the line and with nothing else changed, there is nothing to do.
edit "/$trial/d"
cp "$soul" "$work/confirmed"
run 0 setup "App Lead" --dry-run
says "nothing to change"
says "still confirmed"
silent "$trial"
check test "$(crew setup "App Lead" --dry-run --json | jq -c '[.diff, .done, .failed, (.notes | length)]')" = '["",[],[],1]'
run 0 setup "App Lead"
says "nothing to change"
check cmp "$soul" "$work/confirmed"
# A change of the role reaches both kinds of bot, and the line only the one
# that still had it. Here a rule under Never and one above it changed.
cp -r "$FLEET_BOTS" "$work/library"
chmod -R u+w "$work/library"
sed -i -e 's/^- Weekly briefing: .*/- Weekly briefing: in one line./' -e 's/^- Merge except .*/- Merge at night./' "$work/library/roles/lead/SOUL.md"
export FLEET_BOTS=$work/library
run 0 setup "App Lead" --dry-run
says "+- Merge at night."
says "still confirmed"
silent "$trial"
check cmp "$soul" "$work/confirmed"
run 0 setup "App Lead"
says "wrote SOUL.md"
check grep -qx -- "- Weekly briefing: in one line." "$soul"
check grep -qx -- "- Merge at night." "$soul"
check test "$(lines_in_soul)" = 0
export FLEET_BOTS=$root/homes/bots
crew setup "App Lead" >/dev/null
check cmp "$soul" "$work/confirmed"
# doubt <what the note says>: the line comes back, and the output says why.
doubt() {
  cp "$soul" "$work/doubtful"
  run 0 setup "App Lead" --dry-run
  says "$1"
  says "record it again"
  says "+- Change anything"
  check cmp "$soul" "$work/doubtful"
  run 0 setup "App Lead"
  says "$1"
  check test "$(lines_in_soul)" = 1
  cp "$work/confirmed" "$soul"
}
: >"$soul"; doubt "is empty"
echo >"$soul"
check test "$(crew setup "App Lead" --dry-run --json | jq -c '[(.diff | contains("+- Change anything")), (.notes | map(select(contains("is empty") and contains("record it again"))) | length)]')" = '[true,1]'
rm "$soul"
run 0 setup "App Lead"
says "is missing"
check test "$(lines_in_soul)" = 1
# The doubt is told once: from then on the bot is one that has the line.
run 0 setup "App Lead"
silent "record it again"
cp "$work/confirmed" "$soul"
edit '4,$d'; doubt "does not name this crew's rules"
edit '/^## Never/,$d'; doubt "has no '## Never' section"
edit '/^## Never/q'; doubt "other rules under '## Never'"
edit '$s/.........$//'; doubt "other rules under '## Never'"
edit 1,2d; doubt "more or fewer lines"
edit '/^- Rounds/,/^- Weekly/d'; doubt "more or fewer lines"
# In other words, whatever they are, or in a file someone rewrote.
for reworded in "- Change anything (comments, labels, pull requests, posts anywhere but here) until my owner says I can. I start by reading and reporting only." \
  "- Alterar qualquer coisa antes do aval."; do
  edit "s/^## Never/&\n\n$reworded/"; doubt "other rules under '## Never'"
done
# The rule is there, but not as setup wrote it.
ruled() { cp "$work/ruled" "$soul"; edit "$@"; }
sed "s/^- Merge except/- Change anything (comments, labels, pull requests, posts anywhere but here) $trial\n&/" "$work/confirmed" >"$work/ruled"
ruled "s/$trial/& Confirmed by my owner./"; doubt "something added or changed"
ruled 's/^- Change anything/  &/'; doubt "something added or changed"
ruled "s/$trial/& /"
run 0 setup "App Lead"
silent "record it again"
check test "$(lines_in_soul)" = 1
cp "$work/confirmed" "$soul"
# Blank lines are no doubt.
edit -e '/^$/d' -e '$a\\'
run 0 setup "App Lead"
says "still confirmed"
check cmp "$soul" "$work/confirmed"
edit "s/^## How I work/Trainee mode: propose, never act.\n\n&/"; doubt "more or fewer lines"
edit "s/^- Weekly briefing.*/- I change nothing until told to./"; doubt "in other words: - I change nothing until told to."
edit "s/^- Weekly briefing.*/- \\xff I change nothing until told to./"; doubt "in other words: "
printf '# App Lead\n\nI follow %s/crew.md.\n\n## Never\n\n- Merge.\n' "$crews/me/app" >"$soul"; doubt "other rules under '## Never'"
# Another line changed on purpose is not a doubt, and setup replaces it.
edit "s/^- Weekly briefing.*/- Weekly briefing: none for now./"
run 0 setup "App Lead"
says "still confirmed"
check cmp "$soul" "$work/confirmed"
# A bot set up before setup kept what it wrote is compared with its role.
kept=$HOME/.local/state/fleet/crew-setup/last/lead.lead.md
check grep -qF "$trial" "$kept"
rm "$kept"
run 0 setup "App Lead" --dry-run
says "still confirmed"
check test ! -e "$kept"
# There, a role that added to its rule must not cost a bot the rule.
cp "$work/ruled" "$soul"
sed -i "s/$trial/& My items are no changes./" "$work/library/roles/lead/SOUL.md"
FLEET_BOTS=$work/library run 0 setup "App Lead" --dry-run
says "+- Change anything (comments, labels, pull requests, posts anywhere but here) $trial My items are no changes."
silent "still confirmed"
cp "$work/confirmed" "$soul"
FLEET_BOTS=$work/library run 0 setup "App Lead" --dry-run
says "other rules under '## Never'"
run 0 setup "App Lead"
says "nothing to change"
check test -e "$kept"
# Setup stopped before it kept its copy, or could not keep it.
echo old >"$kept"
run 0 setup "App Lead"
says "still confirmed"
check test "$(grep -cF "$trial" "$kept")" = 1
if [ "$(id -u)" != 0 ]; then
  chmod a-w "$(dirname "$kept")"
  run 1 setup "App Lead"
  says "could not keep a copy"
  says "For you to do in Orca"
  chmod u+w "$(dirname "$kept")"
fi
# The copy alone shows that a bot was set up before.
mv "$lead/skills" "$work/skills"
echo "# App Lead" >"$soul"
run 0 setup "App Lead" --dry-run
says "does not name this crew's rules"
rm -rf "$lead/skills"; mv "$work/skills" "$lead/skills"
cp "$work/confirmed" "$soul"
# The same name with another role is another bot to confirm.
cp "$crews/me/app/crew.json" "$work/plan"
chmod u+w "$crews/me/app/crew.json"
jq '(.bots[] | select(.name == "App Lead")).role = "builder"' "$work/plan" >"$crews/me/app/crew.json"
run 0 setup "App Lead" --dry-run
says "record it again"
says "+$(grep -F "$trial" "$FLEET_BOTS/roles/builder/SOUL.md")"
cp "$work/plan" "$crews/me/app/crew.json"
chmod a-w "$crews/me/app/crew.json"
# A bot that was never set up gets the line without a word about it.
echo "- Change anything until my owner says I can." >"$soul"
rm -r "$lead/skills" "$kept"
cp "$FAKE/automations" "$work/automations"
echo '{"ok":true,"result":{"automations":[]}}' >"$FAKE/automations"
run 0 setup "App Lead"
silent "record it again"
check test "$(lines_in_soul)" = 1
# The efficiency analyst's line is longer, and goes and stays as a whole.
mkdir "$HOME/.orca/bots/efficiency"
echo '{"id":"e1"}' >"$HOME/.orca/bots/efficiency/bot.json"
jq '.result.bots += [{id: "e1", name: "App Efficiency Analyst", agent: "claude"}]' "$FAKE/bots" >"$work/list" && cp "$work/list" "$FAKE/bots"
soul=$HOME/.orca/bots/efficiency/SOUL.md
echo "# App Efficiency Analyst" >"$soul"
run 0 setup "App Efficiency Analyst"
check test "$(grep -cF "$trial My own memory and items are not changes in this sense." "$soul")" = 1
run 0 setup "App Efficiency Analyst"
silent "wrote SOUL.md"
edit "/$trial/d"
cp "$soul" "$work/confirmed"
run 0 setup "App Efficiency Analyst"
silent "wrote SOUL.md"
says "still confirmed"
check cmp "$soul" "$work/confirmed"
check test -z "$(grep "My own memory and items" "$soul")"
cp "$work/automations" "$FAKE/automations"
touch "$FAKE/refuse"
run 1 setup "My Site Analyst"
says "Weekly numbers', off: error: not connected"

[ "$failed" = 0 ] || exit 1
echo "crew-cli: $count cases passed"
