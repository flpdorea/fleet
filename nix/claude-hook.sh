# fleet-claude-hook bash - Claude Code hook (homes/claude-settings.json) that
# opens Lavish boards in Orca's browser, so it happens whenever a board
# opens, whatever the agent does. Notifications on the phone come from
# Orca itself.
# Packaged by the Nix module with writeShellApplication.
#
# A hook must never block or fail the agent: it hands the event JSON to a
# detached copy of itself and exits 0 at once, and that copy swallows every
# error, so an Orca outage goes unnoticed by the agent.

if [ -z "${FLEET_HOOK_INPUT:-}" ]; then
  input=$(mktemp)
  cat >"$input"
  FLEET_HOOK_INPUT=$input setsid -f "$0" "$@" </dev/null >/dev/null 2>&1 || rm -f "$input"
  exit 0
fi
input=$(cat "$FLEET_HOOK_INPUT")
rm -f "$FLEET_HOOK_INPUT"
exec >/dev/null 2>&1

field() { jq -r "$1 // empty" <<<"$input"; }

# Opens a Lavish board in a tab of Orca's built-in browser, in the
# session's worktree, unless a tab already shows it: lavish-axi prints
# "opened" every time a board is re-run, not only the first.
browser_tab() {
  local url=$1 top
  local wt=()
  top=$(git -C "$(field .cwd)" rev-parse --show-toplevel) && wt=(--worktree "path:$top")
  orca tab list --worktree all --json </dev/null \
    | jq -e --arg url "$url" 'any(.result.tabs[]; .url == $url)' >/dev/null && return 0
  orca tab create --url "$url" "${wt[@]}" --json </dev/null
}

# A Bash command opened a Lavish board (a plan, an issue draft, an
# escalation): open it in Orca's browser. lavish-axi prints the session's
# Tailscale URL.
bash_tool() {
  local cmd out url
  local run='(^|[;&|(]|&&)[[:space:]]*'
  cmd=$(field .tool_input.command)
  [[ $cmd =~ ${run}(npx[[:space:]]+(-y[[:space:]]+)?)?lavish-axi[[:space:]] ]] || return 0
  out=$(jq -r '[.tool_response.stdout, .tool_response.stderr] | map(select(.)) | join("\n")' <<<"$input")
  grep -qE '^ *status: (opened|reopened|ready)$' <<<"$out" || return 0
  url=$(sed -n 's/^ *url: "\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' <<<"$out" | head -1)
  [ -n "$url" ] || return 0
  browser_tab "$url"
}

case "${1:-}" in
  bash) bash_tool || true ;;
esac
exit 0
