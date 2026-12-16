# fleet-daily-summary - posts the last day's summary to Discord.
#
# Reads Prometheus and Loki for the last 24 hours: what the agents did and
# what it took from the plan, how the machine and the services fared, the
# status pages' incidents, and a few hints drawn from those figures. Posts
# it as a Discord embed to the webhook in $CREDENTIALS_DIRECTORY/webhook.
# Packaged by the Nix module with writeShellApplication; needs
# FLEET_PROMETHEUS and FLEET_LOKI (base URLs), and FLEET_GRAFANA_PORT.
# With --dry-run, prints the message instead of posting it.

dry_run=false
[ "${1:-}" = "--dry-run" ] && dry_run=true

# One number from an instant query, "0" when it returns nothing.
prom() {
  curl -sf --get "$FLEET_PROMETHEUS/api/v1/query" --data-urlencode "query=$1" \
    | jq -r '.data.result[0].value[1] // "0"'
}
# Every series of an instant query, as "label<TAB>value" lines.
prom_by() {
  curl -sf --get "$FLEET_PROMETHEUS/api/v1/query" --data-urlencode "query=$1" \
    | jq -r --arg l "$2" '.data.result[] | "\(.metric[$l] // "")\t\(.value[1])"'
}
loki() {
  curl -sf --get "$FLEET_LOKI/loki/api/v1/query" --data-urlencode "query=$1" \
    | jq -r '.data.result[0].value[1] // "0"'
}

inc() { echo "sum(increase($1[24h] anchored))"; }
ev() { echo "{service_name=\"claude-code\"} | event_name=\"$1\""; }
count() { loki "sum(count_over_time($(ev "$1") $2 [24h]))"; }

value=$(prom "$(inc claude_code_cost_usage_USD_total)")
tokens=$(prom "$(inc claude_code_token_usage_tokens_total)")
cache=$(prom "$(inc 'claude_code_token_usage_tokens_total{type="cacheRead"}') / $(inc 'claude_code_token_usage_tokens_total{type=~"input|cacheRead|cacheCreation"}')")
sessions=$(prom "$(inc claude_code_session_count_total)")
agent_time=$(prom "$(inc 'claude_code_active_time_seconds_total{type="cli"}')")
your_time=$(prom "$(inc 'claude_code_active_time_seconds_total{type="user"}')")
commits=$(prom "$(inc claude_code_commit_count_total)")
prs=$(prom "$(inc claude_code_pull_request_count_total)")
added=$(prom "$(inc 'claude_code_lines_of_code_count_total{type="added"}')")
removed=$(prom "$(inc 'claude_code_lines_of_code_count_total{type="removed"}')")
prompts=$(count user_prompt "")
requests=$(count api_request "")
api_errors=$(count api_error "")
gave_up=$(count api_retries_exhausted "")
tool_calls=$(count tool_result "")
tool_failed=$(count tool_result '| success="false"')

disk=$(prom '100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})')
memory=$(prom 'max_over_time((100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes))[24h:5m])')
failed=$(prom 'count(systemd_unit_state{state="failed"} == 1)')
restarts=$(prom 'sum(increase(systemd_service_restart_total[24h]))')
oom=$(prom 'sum(increase(node_vmstat_oom_kill[24h]))')

# Plain arithmetic and formatting, in awk.
calc() { awk "BEGIN { printf \"%s\", ($1) }"; }
num() {
  awk -v n="$1" 'BEGIN {
    if (n >= 1e9) printf "%.1fB", n / 1e9; else if (n >= 1e6) printf "%.1fM", n / 1e6;
    else if (n >= 1e3) printf "%.1fk", n / 1e3; else printf "%.0f", n }'
}
pct() { awk -v n="$1" 'BEGIN { printf "%.0f%%", n * 100 }'; }
dur() {
  awk -v s="$1" 'BEGIN {
    if (s >= 3600) printf "%dh%02dm", s / 3600, (s % 3600) / 60;
    else if (s >= 60) printf "%dm", s / 60; else printf "%ds", s }'
}
gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }

# The plan, per context: each window's use and where the week is heading.
plan=""
while IFS=$'\t' read -r ctx _; do
  [ -n "$ctx" ] || continue
  line="**$ctx**"
  while IFS=$'\t' read -r window used; do
    line+=" · $window $(pct "$used")"
  done < <(prom_by "max by (window) (fleet_plan_used_ratio{fleet_context=\"$ctx\",provider=\"claude\"})" window | sort)
  week_pace=$(prom "100 * max(fleet_plan_used_ratio{fleet_context=\"$ctx\",provider=\"claude\",window=\"weekly\"}) / clamp_min(1 - (max(fleet_plan_resets_at_seconds{fleet_context=\"$ctx\",provider=\"claude\",window=\"weekly\"}) - time()) / (max(fleet_plan_window_minutes{fleet_context=\"$ctx\",provider=\"claude\",window=\"weekly\"}) * 60), 0.02)")
  line+=" · week on pace for $(printf "%.0f" "$week_pace")%"
  plan+="$line"$'\n'
done < <(prom_by 'max by (fleet_context) (fleet_plan_up)' fleet_context)
[ -n "$plan" ] || plan="No plan usage reported."

# Where the value went: the top repositories and models.
top() {
  prom_by "topk(3, sum by ($1) (increase(claude_code_cost_usage_USD_total{$1!=\"\"}[24h] anchored)))" "$1" \
    | sort -t$'\t' -k2 -gr | awk -F'\t' '{ printf "%s%s $%.2f", (NR > 1 ? ", " : ""), $1, $2 }'
}
top_repos=$(top vcs_repository_name)
top_models=$(top model)

incidents=$(prom_by 'max by (statuspage, incident) (max_over_time(statuspage:incident:impact[24h]))' incident | cut -f1 | head -5 | paste -sd ';' - | sed 's/;/; /g')

# Hints: what the figures suggest doing differently.
hints=()
# A failed attempt logs api_error and no api_request.
attempts=$(calc "$requests + $api_errors")
if gt "$attempts" 0; then
  gt 0.7 "$cache" && gt "$tokens" 100000 &&
    hints+=("Only $(pct "$cache") of the input came from the prompt cache: long pauses mid-session and edits to CLAUDE.md or settings rebuild it.")
  per_prompt=$(calc "$prompts > 0 ? $requests / $prompts : 0")
  gt "$per_prompt" 15 &&
    hints+=("$(printf '%.0f' "$per_prompt") API requests per prompt: agents loop long before answering. Narrower prompts, or a plan first, cut that.")
  gt "$(calc "$api_errors / $attempts")" 0.05 &&
    hints+=("$(pct "$(calc "$api_errors / $attempts")") of the API requests failed: see the API dashboard and Claude's status page.")
fi
gt "$tool_calls" 20 && gt "$(calc "$tool_failed / $tool_calls")" 0.15 &&
  hints+=("$(pct "$(calc "$tool_failed / $tool_calls")") of the tool calls failed: the Tools dashboard shows which.")
gt "$agent_time" 0 && gt "$your_time" 0 &&
  hints+=("The agents worked $(printf '%.1f' "$(calc "$agent_time / $your_time")") minutes for each minute of yours.")
[ ${#hints[@]} -gt 0 ] || hints=("Nothing stands out.")

# Grafana's address on the tailnet, when tailscale can say.
url=""
if dns=$(tailscale status --json 2>/dev/null | jq -er '.Self.DNSName | rtrimstr(".")'); then
  url="http://$dns:$FLEET_GRAFANA_PORT/d/claude-overview"
fi

color=3066993 # green
{ gt "$failed" 0 || gt "$oom" 0 || gt "$disk" 90; } && color=15158332 # red

agents="$(num "$sessions") sessions · $(num "$prompts") prompts · $(num "$tokens") tokens · \$$(printf '%.2f' "$value") API-equivalent
Cache reads $(pct "$cache") · agents $(dur "$agent_time"), you $(dur "$your_time")
$(num "$commits") commits · $(num "$prs") PRs · +$(num "$added") −$(num "$removed") lines"
[ -n "$top_repos" ] && agents+=$'\n'"Repositories: $top_repos"
[ -n "$top_models" ] && agents+=$'\n'"Models: $top_models"
quality="$(num "$requests") API requests, $(num "$api_errors") errors, $(num "$gave_up") given up · $(num "$tool_calls") tool calls, $(num "$tool_failed") failed"
[ -n "$incidents" ] && quality+=$'\n'"Status page incidents: $incidents"
machine="Disk $(printf '%.0f' "$disk")% · memory peak $(printf '%.0f' "$memory")% · $(num "$failed") failed units · $(num "$restarts") restarts · $(num "$oom") OOM kills"

payload=$(jq -n \
  --arg title "Daily summary · $(date +%Y-%m-%d)" --arg url "$url" --argjson color "$color" \
  --arg plan "$plan" --arg agents "$agents" --arg quality "$quality" --arg machine "$machine" \
  --arg hints "$(printf -- '- %s\n' "${hints[@]}")" '
  {username: "fleet", embeds: [({
    title: $title, color: $color,
    fields: [
      {name: "Plan", value: $plan},
      {name: "Agents, last 24 hours", value: $agents},
      {name: "Hints", value: $hints},
      {name: "Quality", value: $quality},
      {name: "Machine", value: $machine}
    ]
  } + (if $url == "" then {} else {url: $url} end))]}')

if $dry_run; then
  jq . <<<"$payload"
  exit 0
fi
# The URL goes through stdin as curl config, not argv, where any local user
# could read it in the process list.
printf 'url = "%s"\n' "$(cat "$CREDENTIALS_DIRECTORY/webhook")" \
  | curl -sf -K - -H 'Content-Type: application/json' -d "$payload" >/dev/null
