#!/usr/bin/env bash
# Checks that the bot library (homes/bots) and fleet's own skills hold
# together: names match folders, front matter and JSON parse, only known
# placeholders are used, and every role is listed where people and the
# Recruiter look for it.
#
#   tests/bot-library.sh
set -euo pipefail
cd "$(dirname "$0")/.."
failed=0
bad() { echo "$*"; failed=1; }

team=$(grep -m1 '^description:' homes/skills/bot-team/SKILL.md)
staff=$(grep -m1 'Propose the crew in your chat' homes/skills/bot-team/SKILL.md)
round=homes/bots/roles/lead/skills/crew-round/SKILL.md
# How fleet crew setup knows a bot its owner confirmed.
eval "$(grep -E "^TRIAL(_WORDS)?='.*'$" nix/crew.sh)"
[ -n "${TRIAL:-}" ] && [ -n "${TRIAL_WORDS:-}" ] || { echo "nix/crew.sh has no TRIAL or TRIAL_WORDS on a line of its own"; exit 1; }
for dir in homes/bots/roles/*/; do
  role=$(basename "$dir")
  never=$(sed '1,/^## Never/d; /^## /,$d' "$dir/SOUL.md" | grep '^- ' || true)
  [[ $never == "$TRIAL"* && $(grep -cF -- "$TRIAL" "$dir/SOUL.md") = 1 ]] || bad "$dir/SOUL.md: its first rule under '## Never' is not the line fleet crew setup looks for (TRIAL in nix/crew.sh), so a bot would lose its owner's confirmation"
  [ "$(wc -l <<<"$never")" -gt 1 ] && [ "$(grep -c '^## Never' "$dir/SOUL.md")" = 1 ] && [[ $(head -n 1 "$dir/SOUL.md") == "# "* ]] && [ -z "$(tail -c 1 "$dir/SOUL.md")" ] ||
    bad "$dir/SOUL.md: fleet crew setup needs a title, one '## Never' with another rule after the first, and a line end at the end"
  like=$(grep -vF -- "$TRIAL" "$dir/SOUL.md" | grep -iE -- "$TRIAL_WORDS" || true)
  [ -z "$like" ] || bad "$dir/SOUL.md: fleet crew setup would take this for the line that waits for the owner's confirmation; say it without the words in TRIAL_WORDS (nix/crew.sh): $like"
  jq -e --arg role "$role" '.role == $role and (.title | length > 0) and (.summary | length > 0 and length <= 45) and .agent != null and (.lookAround | type == "boolean")
    and all(.automations[]; .prompt and .name and (.trigger or .on)) and all(.mcp[]; .name and .source) and (.ownerSteps | type == "array")
    and all((.tools // {})[]; (.ownerSteps | type == "array") and (.mcp | type == "array"))' "$dir/role.json" >/dev/null ||
    bad "$dir/role.json: broken, or its role is not '$role'"
  grep -qF '{{crew}}/crew.md' "$dir/SOUL.md" || bad "$dir/SOUL.md does not name the crew file, so fleet-crew-guard would not know the bot"
  grep -q "^| $role |" docs/bots.md || bad "docs/bots.md has no row for $role"
  [[ $team == *"$role"* && $staff == *"$role"* ]] || bad "bot-team does not list $role"
  [ "$role" = lead ] || grep -qi "${role//-/[ -]}" "$round" || bad "crew-round sends nothing to $role"
  for tool in $(jq -r '.tools // {} | keys[]' "$dir/role.json"); do
    grep -q "^| \`$tool\` |" homes/bots/README.md && grep -q "^| \`$tool\` |" docs/bots.md || bad "the tool $tool of $role is missing from a tools table"
  done
done
# The wizard (fleet crew new) shows every role once, and only real ones.
jq -e --argjson roles "$(jq -s 'map(.role)' homes/bots/roles/*/role.json)" --argjson tools "$(jq -s 'map(.tools // {} | keys[]) | unique' homes/bots/roles/*/role.json)" '
  (.order | sort) == ($roles | sort) and (.tools | keys) == $tools and all(.starters[]; .name and .about and (.roles - $roles) == [])' homes/bots/wizard.json >/dev/null ||
  bad "homes/bots/wizard.json: its order, starters or tools do not match the roles"
[ -z "$(jq -r .title homes/bots/roles/*/role.json | sort | uniq -d)" ] || bad "two roles share a title"

# Orca takes from=me on github.pr_opened only and refuses the automation
# otherwise. "on" is one rule or a list, and from= may name several people.
for file in homes/bots/roles/*/role.json homes/bots/recruiter/role.json; do
  rules=$(jq -r '.automations[] | .name as $name | .on // empty | if type == "array" then .[] else . end
    | select(test("^github\\.pr_opened(\\s|$)") | not) | select(test("\\sfrom=(\\S*,)?me(,|\\s|$)")) | "\($name): \(.)"' "$file") ||
    bad "$file: cannot read what its automations run on"
  [ -z "$rules" ] || bad "$file: from=me works on github.pr_opened only: $rules"
done

# Scripts are copied as they are; {{ }} there is a query's own syntax.
unknown=$(grep -rnoE --exclude='*.sh' '\{\{[^}]*\}\}' homes/bots/roles homes/bots/recruiter homes/bots/CREW.md.tmpl | grep -vE '\{\{(name|project|repo|checkout|crew)\}\}$' || true)
[ -z "$unknown" ] || bad "unknown placeholders: $unknown"

for file in homes/skills/*/SKILL.md homes/bots/roles/*/skills/*/SKILL.md; do
  name=$(basename "$(dirname "$file")")
  [ "$(sed -n 1p "$file")" = --- ] && [ "$(sed -n 2p "$file")" = "name: $name" ] || bad "$file: its name is not '$name'"
  # An unquoted ": " or " #" in a value is not valid YAML.
  description=$(sed -n '3s/^description: //p' "$file")
  [ -n "$description" ] || bad "$file: no description on line 3"
  [[ $description == [\"\']* ]] || [[ $description != *": "* && $description != *" #"* ]] || bad "$file: quote the description, or drop the ': ' or ' #' in it"
done

[ "$failed" = 0 ] || exit 1
echo "bot-library: $(ls homes/bots/roles | wc -l) roles hold together"
