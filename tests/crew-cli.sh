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
  *) echo "fake orca: $*" >&2; exit 1 ;;
esac
ORCA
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

[ "$failed" = 0 ] || exit 1
echo "crew-cli: $count cases passed"
