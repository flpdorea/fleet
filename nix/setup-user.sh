# Prepares one context user. Runs as that user, from the
# fleet-setup-<context> service. Variables set by the Nix module:
#   FLEET_CONTEXT, FLEET_CLAUDE_SETTINGS, FLEET_CLAUDE_MD,
#   FLEET_CLAUDE_SKILLS, FLEET_BOTS
set -euo pipefail

FLEET="$HOME/fleet"
mkdir -p "$HOME/.local/bin" "$HOME/.npm-global" "$FLEET"
printf '%s\n' "$FLEET_CONTEXT" >"$FLEET/.context"
# Left over from the ntfy notifications that Orca's own replaced.
rm -rf "$FLEET/.ntfy-topic" "$HOME/.cache/fleet/notify"
# Left over from Lavish, which Orca's inline chat visuals replaced: its
# skill (no longer in the skills fleet installs) and any board server
# still running from npx.
rm -rf "$HOME/.claude/skills/lavish"
pkill -u "$(id -u)" -f lavish-axi || true
rm -f "$FLEET/.ready"

# The bot library (homes/bots), read-only in the store, where bots and the
# bot-team skill read it. See docs/bots.md.
mkdir -p "$HOME/.config/fleet"
[ -L "$HOME/.config/fleet/bots" ] || rm -rf "$HOME/.config/fleet/bots"
ln -sfn "$FLEET_BOTS" "$HOME/.config/fleet/bots"

# Remove what firstmate left behind on machines set up before Orca's own
# skills replaced it: its clone, Kun Chen's tools it installed (no-mistakes,
# treehouse, the *-axi family) and the hooks and skills those tools added.
# Each step is a no-op once the user is clean.
if [ -d "$HOME/.no-mistakes" ]; then
  echo "removing no-mistakes"
  no-mistakes daemon stop >/dev/null 2>&1 || true
  pkill -u "$(id -u)" -f "$HOME/.no-mistakes/bin/no-mistakes" || true
fi
rm -rf "$FLEET/firstmate" "$HOME/.no-mistakes" \
  "$HOME/.local/bin/no-mistakes" "$HOME/.local/bin/treehouse" \
  "$HOME/.claude/skills/no-mistakes" "$HOME/.agents/skills/no-mistakes" \
  "$HOME/.pi/agent/skills/no-mistakes"
rm -f "$HOME"/.config/systemd/user/no-mistakes-daemon-*.service \
  "$HOME"/.config/systemd/user/*.wants/no-mistakes-daemon-*.service \
  "$HOME"/.config/opencode/plugins/axi-*.js

mapfile -t axi < <(npm ls -g --depth=0 --parseable 2>/dev/null \
  | sed -n 's|.*/node_modules/||p' | grep -E -- '-axi$' || true)
if [ ${#axi[@]} -gt 0 ]; then
  echo "removing ${axi[*]}"
  npm uninstall -g "${axi[@]}" >/dev/null
fi

# The *-axi tools register themselves as SessionStart hooks; drop those
# entries and keep every other hook (Orca's among them).
drop_axi_hooks() {
  local f=$1 tmp
  [ -f "$f" ] || return 0
  tmp=$(mktemp)
  jq '
    if (.hooks.SessionStart | type) == "array" then
      .hooks.SessionStart |= map(select(any(.hooks[]?; (.command // "") | test("^[a-z-]+-axi$")) | not))
    else . end' "$f" >"$tmp" && cat "$tmp" >"$f"
  rm -f "$tmp"
}
drop_axi_hooks "$HOME/.claude/settings.json"
drop_axi_hooks "$HOME/.codex/hooks.json"

# Orca's own orchestration skills, installed globally for Claude Code
# (~/.claude/skills). The skills CLI fetches them from the Orca repo, so
# they are not pinned; reinstalling just refreshes them.
echo "installing Orca skills for claude-code"
orca skills install --skill orca-cli --skill orchestration --agent claude-code

# Our Claude Code settings (homes/claude-settings.json), merged over the
# user's: Orca writes its hooks and status line to the same file, so it
# is never replaced. Keys set here win on every run, even over /config.
# Hooks are lists that Orca fills too, so ours are appended to each
# event's list instead, after dropping the entries a previous run added:
# fleet-crew-guard, and fleet-claude-hook, which fleet no longer ships. The
# global instructions (homes/CLAUDE.md) belong to the repo and are replaced
# on every run.
echo "applying Claude Code settings and instructions"
mkdir -p "$HOME/.claude"
install -m 644 "$FLEET_CLAUDE_MD" "$HOME/.claude/CLAUDE.md"
settings="$HOME/.claude/settings.json"
[ -s "$settings" ] || echo '{}' >"$settings"
tmp=$(mktemp)
jq -s '
  .[0] as $user | .[1] as $ours
  | ($user * ($ours | del(.hooks)))
  | .hooks = (reduce (($ours.hooks // {}) | to_entries[]) as $e (
      ($user.hooks // {})
      | map_values(map(select(any(.hooks[]?; (.command // "") | test("^fleet-(claude-hook|crew-guard)")) | not)));
      .[$e.key] = (.[$e.key] // []) + $e.value)
    # Events left with no hook once ours are dropped (Notification and Stop,
    # which fleet no longer uses) go too.
    | with_entries(select(.value != [])))' \
  "$settings" "$FLEET_CLAUDE_SETTINGS" >"$tmp" && cat "$tmp" >"$settings"

# OpenTelemetry (nix/monitoring.nix): with monitoring on, its variables go
# into the env block, plus fleet.context so every metric, event and span
# says which context it came from; with monitoring off, they come out.
if [ -n "${FLEET_CLAUDE_TELEMETRY:-}" ]; then
  echo "applying Claude Code telemetry settings"
  jq -s --arg ctx "$FLEET_CONTEXT" '
    .[0] as $user | .[1] as $tel
    | ($tel.env + {OTEL_RESOURCE_ATTRIBUTES: "fleet.context=\($ctx)"}) as $env
    | if $tel.enable
      then $user | .env = ((.env // {}) + $env)
      else $user | .env = ((.env // {}) | with_entries(select(.key as $k | $env | has($k) | not)))
      end
    | if .env == {} then del(.env) else . end' \
    "$settings" "$FLEET_CLAUDE_TELEMETRY" >"$tmp" && cat "$tmp" >"$settings"
fi
rm -f "$tmp"

# orca-otel-exporter's defaults file, in Orca's user data folder: with
# monitoring on, it turns on the plugin's polling of the Orca CLI, which
# tells each bot's usage apart; with monitoring off, it comes out. Orca has
# no way to set a plugin's settings outside the app, so the plugin reads
# this file for settings never changed in Orca's Settings (docs/operations.md).
orca_defaults="$HOME/.config/orca/otel-exporter.json"
if [ -n "${FLEET_CLAUDE_TELEMETRY:-}" ] && jq -e '.enable' "$FLEET_CLAUDE_TELEMETRY" >/dev/null; then
  mkdir -p "$(dirname "$orca_defaults")"
  echo '{"pollCli": true}' >"$orca_defaults"
else
  rm -f "$orca_defaults"
fi

# Our skills (homes/skills), Anthropic's skill-creator and Matt Pocock's,
# replaced on every run. Store copies are read-only, so make them writable again.
echo "installing Claude Code skills"
mkdir -p "$HOME/.claude/skills"
for skill in "$FLEET_CLAUDE_SKILLS"/*/; do
  dest="$HOME/.claude/skills/$(basename "$skill")"
  rm -rf "$dest"
  cp -r "${skill%/}" "$dest"
  chmod -R u+w "$dest"
done

# The caveman plugin (terse replies, on by default), from the marketplace
# declared in homes/claude-settings.json. Not pinned: every run refreshes
# the marketplace and updates the plugin. A network failure must not
# block the rest of the setup; the next rebuild retries.
echo "installing the caveman plugin"
{ claude plugin marketplace add JuliusBrussee/caveman \
    && claude plugin marketplace update caveman \
    && claude plugin install caveman@caveman \
    && claude plugin update caveman@caveman; } >/dev/null \
  || echo "caveman install failed; run 'claude plugin install caveman@caveman' as $FLEET_CONTEXT" >&2

# GitHub CLI extensions: gh-stack for stacked PRs (homes/skills/gh-stack),
# and gh-signoff for crews whose plan names a sign-off script
# (homes/bots/README.md). They need the network, and usually `gh auth login`
# for rate limits; a failure must not block the rest of the setup, and the
# next rebuild retries.
# The list is read first: grep -q in a pipe would stop a gh that is still
# writing, and an installed extension would look missing.
extensions=$(gh extension list 2>/dev/null) || extensions=
for ext in github/gh-stack basecamp/gh-signoff; do
  if grep -q "$ext" <<<"$extensions"; then
    gh extension upgrade "${ext#*/}" >/dev/null 2>&1 || true
  else
    echo "installing the ${ext#*/} extension"
    gh extension install "$ext" || echo "${ext#*/} install failed; run 'gh extension install $ext' as $FLEET_CONTEXT" >&2
  fi
done

# Default language runtimes from /etc/mise/config.toml (homes/mise.toml).
# Already installed versions are skipped. A failed download must not block
# the rest of the setup; the next rebuild or a manual `mise install` retries.
echo "installing default runtimes with mise"
cd "$HOME"
MISE_YES=1 mise install || echo "mise install failed; run it again as $FLEET_CONTEXT" >&2

touch "$FLEET/.ready"
echo "fleet ready"
