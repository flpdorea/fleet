# fleet - day-to-day command on the VPS (one Linux user per context, plus root).
# Packaged by the Nix module with writeShellApplication.

usage() {
  cat <<'EOF'
fleet - coding agents on this server, run by Orca and followed from the Orca app.

Usage: fleet <command>

As a context user (personal, work):
  login     set up the git identity, GitHub and the agent's login
  pair      print the link that connects the Orca app to this server
            [--mobile: the QR code and link for Orca Mobile instead]
  status    show whether setup ran, whether the Orca server is ready and
            whether the orca-otel-exporter plugin is installed
  plugins   show whether fleet's Orca plugin (orca-otel-exporter, which feeds the
            Orca dashboard) is installed at the version fleet pins
            [approve: show what it may do, and install it once you agree]
  crew      the crews of Orca bots that work on your projects: create one step
            by step (crew new), list the roles, show, check and change a crew
            [fleet crew help]

Services (orca, setup, agent-comments) of your context, or as root
of every context, or of the one given with --context <ctx>:
  services           list them: state, and for agent-comments
                     the last and next runs
  start <service>    start it; for agent-comments, resume polling
  stop <service>     stop it; for agent-comments, pause polling
                     until the next boot or fleet rebuild
                     (fleet.disabledServices in /etc/nixos/fleet.nix turns it
                     off for good)
  restart <service>  restart it; restarting orca kills the agents running in
                     it, so it asks first (--force does not)
  run <service>      run agent-comments once, now
  logs <service>     show the end of its log
                     [-n <lines>] [-f to follow what it writes next]

Anyone:
  dashboards  print the Grafana address (tailnet only); as root, also the
              admin password, which changing a dashboard needs
              [--reset-password, as root: make Grafana's admin password
              the one printed again, after it was changed in Grafana]

As root:
  rebuild   update to the latest release (or the branch it follows) and apply it
            --ref <tag|branch>  switch to another release or branch
  alerts    set the Discord webhook of each alert channel, test each one,
            and apply them (no rebuild)
            [test: post a test message to every channel set]
            [summary: post the daily summary now; --dry-run prints it]

  help      show this message
EOF
}

# Loads this user's context. Every command needs it but help, rebuild and,
# as root, the service commands.
context() {
  FLEET="$HOME/fleet"
  CTX=$(cat "$FLEET/.context" 2>/dev/null) || {
    echo "fleet: this user is not a fleet context (or its setup has not run yet)" >&2
    exit 1
  }
  PORT=$(jq -r --arg c "$CTX" '.[$c].orcaPort' /etc/fleet/contexts.json)
  LOG="/var/log/fleet/orca-$CTX.log"
}

# The services a context runs, by the names fleet takes for them.
SERVICES="orca setup keyring agent-comments"

# unit <ctx> <service>: the systemd unit fleet acts on for a service. The
# polled services act on their timer, so stopping one pauses the polling.
unit() {
  case "$2" in
    orca)  echo "orca-serve-$1.service" ;;
    setup) echo "fleet-setup-$1.service" ;;
    keyring) echo "fleet-keyring-$1.service" ;;
    agent-comments) echo "fleet-$2-$1.timer" ;;
    *) echo "fleet: unknown service: $2 (one of: $SERVICES)" >&2; return 1 ;;
  esac
}

# Parses the arguments of the service commands into SVC, FORCE and CTXS, the
# contexts to act on: the user's own; as root, the one given with --context,
# or else every context.
targets() {
  local ctx=""
  SVC="" FORCE=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --context) ctx=${2:?usage: --context <ctx>}; shift 2 ;;
      --force)   FORCE=1; shift ;;
      -*) echo "fleet: unknown option: $1" >&2; exit 1 ;;
      *)
        [ -z "$SVC" ] || { echo "fleet: unexpected argument: $1" >&2; exit 1; }
        SVC=$1; shift ;;
    esac
  done
  if [ "$(id -u)" -eq 0 ]; then
    if [ -n "$ctx" ]; then
      jq -e --arg c "$ctx" 'has($c)' /etc/fleet/contexts.json >/dev/null ||
        { echo "fleet: no context $ctx on this machine" >&2; exit 1; }
      CTXS=("$ctx")
    else
      mapfile -t CTXS < <(jq -r 'keys[]' /etc/fleet/contexts.json)
    fi
  else
    context
    [ -z "$ctx" ] || [ "$ctx" = "$CTX" ] ||
      { echo "fleet: as $CTX, you can only manage $CTX's services" >&2; exit 1; }
    CTXS=("$CTX")
  fi
}

# Lists each target context's services: whether they run and since when, and
# for the polled ones how the last run went and when the next one is.
services() {
  local ctx svc u state detail job last next
  printf '%-10s %-15s %-8s %s\n' CONTEXT SERVICE STATE DETAIL
  for ctx in "${CTXS[@]}"; do
    for svc in $SERVICES; do
      u=$(unit "$ctx" "$svc")
      state=$(systemctl show -P ActiveState "$u")
      case "$u" in
        *.timer)
          job="${u%.timer}.service"
          if [ "$(systemctl show -P ActiveState "$job")" = activating ]; then state=running
          elif [ "$(systemctl show -P LoadState "$u")" = not-found ]; then state=off
          elif [ "$state" = active ]; then state=polling
          else state=paused; fi
          last=$(systemctl show -P LastTriggerUSec "$u")
          next=$(systemctl list-timers --all --output=json "$u" | jq -r '.[0].next // 0')
          if [ -n "$last" ]; then detail="last $last ($(systemctl show -P Result "$job"))"
          else detail="never ran"; fi
          [ "$next" -eq 0 ] || detail+=", next $(date -d "@$((next / 1000000))" '+%a %F %T %Z')"
          [ "$state" != off ] || detail="turned off in fleet.disabledServices"
          ;;
        *)
          detail="$(systemctl show -P SubState "$u") since $(systemctl show -P StateChangeTimestamp "$u")"
          ;;
      esac
      printf '%-10s %-15s %-8s %s\n' "$ctx" "$svc" "$state" "$detail"
    done
  done
}

# manage <start|stop|restart> <service>: acts on the service's unit in each
# target context. A context user may do it for its own units only, which
# polkit allows (nix/module.nix).
manage() {
  local verb=$1 ctx u answer
  shift
  targets "$@"
  [ -n "$SVC" ] || { echo "usage: fleet $verb <service> (one of: $SERVICES)" >&2; exit 1; }
  unit "${CTXS[0]}" "$SVC" >/dev/null
  if [ "$SVC" = orca ] && [ "$verb" != start ] && [ -z "$FORCE" ]; then
    echo "fleet: this kills the agents running in the Orca server of: ${CTXS[*]}"
    read -r -p "Go on? [y/N] " answer || answer=
    [ "$answer" = y ] || { echo "fleet: nothing done (--force skips this question)" >&2; exit 1; }
  fi
  # A failure in one context does not skip the others.
  local status=0
  for ctx in "${CTXS[@]}"; do
    u=$(unit "$ctx" "$SVC")
    if [ "$(systemctl show -P LoadState "$u")" = not-found ]; then
      echo "fleet: $SVC is off for $ctx in fleet.disabledServices; fleet run $SVC runs it once" >&2
      continue
    fi
    echo "fleet: $verb $u"
    systemctl "$verb" "$u" || status=1
  done
  return "$status"
}

# run <service>: runs a polled service once, now, and waits for it to end.
run() {
  local ctx job
  targets "$@"
  case "$SVC" in
    agent-comments) ;;
    *) echo "usage: fleet run agent-comments" >&2; exit 1 ;;
  esac
  local status=0
  for ctx in "${CTXS[@]}"; do
    job="fleet-$SVC-$ctx.service"
    echo "fleet: run $job"
    systemctl start "$job" || status=1
  done
  return "$status"
}

# logs <service> [-n <lines>] [-f]: the end of the service's log in each
# target context, /var/log/fleet/<service>-<ctx>.log (nix/module.nix), and
# with -f what it writes next.
logs() {
  local lines=50 follow="" ctx args=() files=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -f|--follow) follow=1; shift ;;
      -n|--lines)  lines=${2:?usage: -n <lines>}; shift 2 ;;
      *) args+=("$1"); shift ;;
    esac
  done
  [[ $lines =~ ^[0-9]+$ ]] || { echo "fleet logs: -n takes a number of lines" >&2; exit 1; }
  targets "${args[@]}"
  [ -n "$SVC" ] || { echo "usage: fleet logs <service> (one of: $SERVICES) [-n <lines>] [-f]" >&2; exit 1; }
  unit "${CTXS[0]}" "$SVC" >/dev/null
  for ctx in "${CTXS[@]}"; do files+=("/var/log/fleet/$SVC-$ctx.log"); done
  if [ -n "$follow" ]; then exec tail -n "$lines" -F "${files[@]}"; fi
  tail -n "$lines" "${files[@]}"
}

# The release series a tag belongs to: below 1.0 a minor bump can break
# things (cliff.toml), above it only a major one. v0.4.2 -> v0.4, v1.3.0 -> v1.
series() {
  case "$1" in
    v0.*) echo "${1%.*}" ;;
    *) echo "${1%%.*}" ;;
  esac
}

# The machine follows a branch of the fleet repo, or its releases when
# inputs.fleet.url in /etc/nixos/flake.nix points at a v* tag. On a tag,
# rebuild moves to the latest release, asking first when it may break things;
# --ref <tag|branch> moves to any other tag or branch.
rebuild() {
  [ "$(id -u)" -eq 0 ] || { echo "fleet rebuild: run as root" >&2; exit 1; }
  local flake=/etc/nixos/flake.nix url repo ref target answer
  url=$(sed -n 's/^ *inputs\.fleet\.url = "\(.*\)";$/\1/p' "$flake")
  [[ $url =~ ^github:([^/]+/[^/]+)/(.+)$ ]] ||
    { echo "fleet rebuild: cannot read inputs.fleet.url in $flake" >&2; exit 1; }
  repo=${BASH_REMATCH[1]} ref=${BASH_REMATCH[2]} target=${BASH_REMATCH[2]}

  if [ "${1:-}" = --ref ]; then
    target=${2:?usage: fleet rebuild --ref <tag|branch>}
    shift 2
  elif [[ $ref == v* ]]; then
    target=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" | jq -r .tag_name)
    if [ "$(series "$target")" != "$(series "$ref")" ]; then
      echo "fleet: $target may need manual steps; read https://github.com/$repo/releases first."
      read -r -p "Move from $ref to $target? [y/N] " answer || answer=
      [ "$answer" = y ] || target=$ref
    fi
  fi

  if [ "$target" != "$ref" ]; then
    git ls-remote --exit-code "https://github.com/$repo" "refs/tags/$target" "refs/heads/$target" >/dev/null ||
      { echo "fleet rebuild: $repo has no tag or branch $target" >&2; exit 1; }
    echo "fleet: $ref -> $target"
    sed -i "s|^\( *inputs\.fleet\.url = \"github:$repo/\).*\";$|\1$target\";|" "$flake"
  fi
  local status=0 old rev start=$SECONDS took system
  old=$(locked_rev)
  system=$(readlink /run/current-system)
  nix flake update fleet --flake /etc/nixos && nixos-rebuild switch --flake /etc/nixos#fleet "$@" || status=$?
  rev=$(locked_rev)
  took=$((SECONDS - start))
  if [ "$took" -ge 60 ]; then took="$((took / 60)) min"; else took="${took}s"; fi
  if [ "$status" -ne 0 ]; then
    # Only a failure before the switch leaves the old system running for sure.
    if [ "$(readlink /run/current-system)" = "$system" ]; then
      echo "fleet: update failed (exit $status after $took). Still on $old." >&2
    else
      echo "fleet: update failed (exit $status after $took)." >&2
    fi
  elif [ "$rev" != "$old" ]; then
    echo "fleet: updated to $target ($rev), up from $old. Took $took."
  elif [ "$(readlink /run/current-system)" != "$system" ]; then
    # The same fleet commit, with a changed /etc/nixos (a context, a setting).
    echo "fleet: new configuration of $target ($rev). Took $took."
  else
    echo "fleet: up to date on $target ($rev). Took $took."
  fi
  return "$status"
}

# The fleet commit /etc/nixos/flake.lock pins, shortened.
locked_rev() {
  jq -r '.nodes.fleet.locked.rev // "?" | .[0:7]' /etc/nixos/flake.lock 2>/dev/null || echo "?"
}

login() {
  local name email
  printf '\n\033[1m--- %s ---\033[0m\n' "$CTX"
  if [ -z "$(git config --global user.email || true)" ]; then
    read -r -p "Commit author name ($CTX): " name
    read -r -p "Commit author email ($CTX): " email
    git config --global user.name "$name"
    git config --global user.email "$email"
  fi

  if ! gh auth status >/dev/null 2>&1; then
    echo "GitHub ($CTX): open the link, enter the code and sign in with this context's account."
    # --insecure-storage keeps the token in ~/.config/gh/hosts.yml (mode
    # 600), as before the keyring. The services that use gh also reach the
    # keyring, but only while fleet-keyring runs; hosts.yml does not
    # depend on it.
    gh auth login --hostname github.com --git-protocol https --web --insecure-storage
  fi
  gh auth setup-git >/dev/null

  if ! claude auth status >/dev/null 2>&1; then
    echo
    echo "Claude: sign in with this context's account. Then /exit."
    read -r -p "Press Enter to open Claude... " _
    (cd "$HOME" && claude) || true
  fi
}

pair() {
  if [ "${1:-}" = "--mobile" ]; then
    pair_mobile
    return
  fi
  [ $# -eq 0 ] || { echo "usage: fleet pair [--mobile]" >&2; exit 1; }
  local url
  url=$(grep -oE '[a-z][a-z0-9+.-]*://[^[:space:]"]+' "$LOG" 2>/dev/null \
    | grep -v -E '://(127\.0\.0\.1|localhost)' | tail -1 || true)
  if [ -n "$url" ]; then
    printf '%s (port %s):\n  %s\n  Treat this link like a password.\n' "$CTX" "$PORT" "$url"
  else
    echo "$CTX: the Orca server has not printed a link yet. See: tail -n 50 $LOG"
  fi
}

# Orca Mobile does not take the server's access link: it pairs with an offer
# the running server makes on request, pointed at the Tailscale address the
# server advertises. Nothing restarts and existing clients stay connected.
pair_mobile() {
  local ip
  ip=$(tailscale ip -4 2>/dev/null | head -1 || true)
  if [ -z "$ip" ]; then
    echo "$CTX: no Tailscale IP; as root, run: tailscale up" >&2
    exit 1
  fi
  orca pair --mobile --address "$ip"
}

# fleet's Orca plugin, orca-otel-exporter: it exports the context's workspace and agent
# lifecycle to the monitoring stack. Orca installs a plugin that runs code
# only once its user approves it, version by version, so fleet cannot install
# it unattended: `fleet plugins approve` installs it from the store path the
# fleet package pins, after the user agrees.
plugin_key() { jq -r '"local." + .id' "$FLEET_ORCA_OTEL/orca-plugin.json"; }
plugin_version() { jq -r .version "$FLEET_ORCA_OTEL/orca-plugin.json"; }

plugins() {
  case "${1:-}" in
    "") plugins_status ;;
    approve) plugins_approve ;;
    *) echo "usage: fleet plugins [approve]" >&2; exit 1 ;;
  esac
}

plugins_status() {
  local key want list have
  key=$(plugin_key)
  want=$(plugin_version)
  if ! list=$(orca plugin list --json 2>/dev/null); then
    echo "orca-otel-exporter: unknown, the Orca server does not answer (systemctl status orca-serve-$CTX)"
    return
  fi
  have=$(jq -r --arg k "$key" '.result.plugins[]? | select(.pluginKey == $k)
      | "\(.version) \(.status)\(if .needsReconsent then ", needs approval" else "" end)"' <<<"$list")
  if [ -z "$have" ]; then
    echo "orca-otel-exporter: not installed ($want pinned); run: fleet plugins approve"
  elif [ "${have%% *}" != "$want" ]; then
    echo "orca-otel-exporter: $have, but fleet pins $want; run: fleet plugins approve"
  elif [[ $have == *"needs approval"* ]]; then
    echo "orca-otel-exporter: $have; run: fleet plugins approve"
  else
    echo "orca-otel-exporter: $have"
  fi
}

plugins_approve() {
  local out code fingerprint answer
  # Without --approve, Orca refuses a plugin that runs code before writing
  # anything, and says what it would grant.
  if out=$(orca plugin install "$FLEET_ORCA_OTEL" --json 2>/dev/null); then
    echo "orca-otel-exporter $(plugin_version): installed"
    return
  fi
  code=$(jq -r '.error.code // empty' <<<"$out" 2>/dev/null || true)
  case "$code" in
    approval_required|approval_stale) ;;
    *)
      echo "fleet: $(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || echo "$out")" >&2
      exit 1 ;;
  esac
  jq -r '.error.message' <<<"$out"
  fingerprint=$(jq -r '.error.data.approvalFingerprint // empty' <<<"$out")
  if [ -z "$fingerprint" ]; then
    echo "fleet: Orca asked for approval but gave no fingerprint" >&2
    exit 1
  fi
  echo
  read -r -p "Install orca-otel-exporter $(plugin_version) with this access? [y/N] " answer
  case "$answer" in
    y|Y|yes) ;;
    *) echo "Not installed."; exit 1 ;;
  esac
  out=$(orca plugin install "$FLEET_ORCA_OTEL" --approve "$fingerprint" --json 2>/dev/null) || true
  if jq -e '.ok == true' <<<"$out" >/dev/null 2>&1; then
    echo "orca-otel-exporter $(plugin_version): installed. It exports to the collector on this machine."
  else
    echo "fleet: $(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || echo "$out")" >&2
    exit 1
  fi
}

status() {
  printf 'setup: '
  if [ -f "$FLEET/.ready" ]; then echo "ok"; else echo "pending (systemctl status fleet-setup-$CTX)"; fi
  printf 'orca:  '
  orca status --json 2>/dev/null | jq -r '
      (.result.runtime // {}) as $r
      | if .ok == false then "error: \(.error.message // .error.code // "?")"
        elif ($r.reachable // .result.runtimeReachable) == true and ($r.state // .result.runtimeState) == "ready" then "ready"
        else "not ready (\($r.state // .result.runtimeState // "?"))" end' 2>/dev/null \
    || echo "no response (systemctl status orca-serve-$CTX)"
  printf 'plugin: '
  plugins_status
}

# The Grafana address on the tailnet (MagicDNS name, else the Tailscale IP),
# and for root the admin password from /var/lib/fleet/grafana.
dashboards() {
  if [ "${1:-}" = --reset-password ]; then
    [ "$(id -u)" -eq 0 ] || { echo "fleet dashboards --reset-password: run as root" >&2; exit 1; }
    # Grafana applies its admin_password only when it creates its database.
    runuser -u grafana -- grafana cli --homepath /var/lib/grafana \
      admin reset-admin-password "$(cat /var/lib/fleet/grafana/admin-password)" >/dev/null
    echo "Grafana's admin password is the one fleet dashboards prints again."
    return
  fi
  local host port=${FLEET_GRAFANA_PORT:-3000}
  host=$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' | sed 's/\.$//')
  [ -n "$host" ] || host=$(tailscale ip -4 2>/dev/null | head -1)
  [ -n "$host" ] || { echo "fleet: no Tailscale address; is tailscaled up?" >&2; exit 1; }
  echo "Grafana: http://$host:$port (anyone on the tailnet can view)"
  if [ "$(id -u)" -eq 0 ]; then
    echo "Admin:   admin / $(cat /var/lib/fleet/grafana/admin-password)"
  else
    echo "Admin:   run 'fleet dashboards' as root for the password"
  fi
}

# --- Alerts ---------------------------------------------------------------
# Each Discord channel's webhook URL lives in its own file, read by Grafana
# (the alerts) and fleet-daily-summary (the summary). fleet-grafana-alerting
# provisions the channels that have one when Grafana starts.

DISCORD=/var/lib/fleet/discord
CHANNELS="critical warnings cost quality summary"

channel_about() {
  case "$1" in
    critical) echo "the machine or a context down, or about to be" ;;
    warnings) echo "what is drifting and needs a look this week" ;;
    cost)     echo "the plan's windows close to their limits, or on pace to hit them" ;;
    quality)  echo "Claude failing: API errors, requests given up, incidents" ;;
    summary)  echo "the daily summary" ;;
  esac
}

# post <url> <message>: posts to a Discord webhook, the URL on stdin so it
# stays out of the process list.
post() {
  local body
  body=$(jq -nc --arg m "$2" '{username: "fleet", content: $m}')
  printf 'url = "%s"\n' "$1" \
    | curl -fsS --max-time 15 -K - -H 'Content-Type: application/json' -d "$body" >/dev/null
}

alerts() {
  [ "$(id -u)" -eq 0 ] || { echo "fleet alerts: run as root" >&2; exit 1; }
  case "${1:-}" in
    "") alerts_setup ;;
    test) alerts_test ;;
    summary)
      if [ "${2:-}" = --dry-run ]; then alerts_preview; return; fi
      [ -s "$DISCORD/summary" ] || { echo "fleet alerts summary: the summary channel is not set; run fleet alerts" >&2; exit 1; }
      systemctl start fleet-daily-summary && echo "Posted the daily summary." ;;
    *) echo "usage: fleet alerts [test|summary [--dry-run]]" >&2; exit 1 ;;
  esac
}

alerts_setup() {
  install -d -m 0750 -o root -g grafana "$DISCORD"
  echo "For each channel, paste its Discord webhook URL (Edit channel,"
  echo "Integrations, Webhooks, New Webhook, Copy Webhook URL)."
  echo "Enter keeps the current one, - removes it. Nothing is shown as you paste."
  local ch url changed=false
  for ch in $CHANNELS; do
    echo
    if [ -s "$DISCORD/$ch" ]; then echo "$ch: $(channel_about "$ch") [set]"
    else echo "$ch: $(channel_about "$ch") [not set]"; fi
    while :; do
      read -rsp "  webhook URL: " url; echo
      case "$url" in
        "") break ;;
        -) rm -f "$DISCORD/$ch"; changed=true; echo "  removed"; break ;;
        https://discord.com/api/webhooks/*|https://discordapp.com/api/webhooks/*)
          if post "$url" "fleet: $ch alerts ($(channel_about "$ch")) will arrive here."; then
            ( umask 0137; printf '%s\n' "$url" > "$DISCORD/$ch" )
            chgrp grafana "$DISCORD/$ch"
            changed=true
            echo "  saved; a test message was posted to the channel"
            break
          fi
          echo "  Discord refused it; check the URL and paste it again (Enter to skip)" ;;
        *) echo "  not a Discord webhook URL (https://discord.com/api/webhooks/...)" ;;
      esac
    done
  done
  if $changed; then
    systemctl restart grafana
    echo
    echo "Applied: Grafana restarted with the channels set."
  fi
  echo
  for ch in $CHANNELS; do
    if [ -s "$DISCORD/$ch" ]; then printf '  %-9s set\n' "$ch"; else printf '  %-9s not set\n' "$ch"; fi
  done
  [ -s "$DISCORD/critical" ] || [ -s "$DISCORD/warnings" ] || [ -s "$DISCORD/cost" ] || [ -s "$DISCORD/quality" ] \
    || echo "No alert channel set: alerts show in Grafana only."
}

# Runs the summary unit's program as it would run, but printing the
# message instead of posting it.
alerts_preview() {
  local exe env=()
  exe=$(systemctl show -p ExecStart --value fleet-daily-summary | grep -o 'path=[^ ;]*' | head -1)
  exe=${exe#path=}
  [ -n "$exe" ] || { echo "fleet alerts: no fleet-daily-summary unit; is monitoring on?" >&2; exit 1; }
  read -ra vars <<< "$(systemctl show -p Environment --value fleet-daily-summary)"
  for v in "${vars[@]}"; do env+=(-E "$v"); done
  systemd-run --quiet --pipe --wait -p DynamicUser=yes "${env[@]}" "$exe" --dry-run
}

alerts_test() {
  local ch any=false
  for ch in $CHANNELS; do
    [ -s "$DISCORD/$ch" ] || continue
    any=true
    if post "$(cat "$DISCORD/$ch")" "fleet: test message for the $ch channel."; then echo "$ch: posted"
    else echo "$ch: Discord refused it; run fleet alerts to set it again"; fi
  done
  $any || echo "No channel set; run fleet alerts."
}

case "${1:-}" in
  ""|help|-h|--help) usage ;;
  dashboards) shift; dashboards "$@" ;;
  login)   context; login ;;
  pair)    shift; context; pair "$@" ;;
  status)  context; status ;;
  plugins) shift; context; plugins "$@" ;;
  crew)    shift; exec fleet-crew "$@" ;;
  rebuild) shift; rebuild "$@" ;;
  alerts)  shift; alerts "$@" ;;
  services) shift; targets "$@"; services ;;
  start|stop|restart) manage "$@" ;;
  run)     shift; run "$@" ;;
  logs)    shift; logs "$@" ;;
  *)       echo "fleet: unknown command: $1" >&2; usage >&2; exit 1 ;;
esac
