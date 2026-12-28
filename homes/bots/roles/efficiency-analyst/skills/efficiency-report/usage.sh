#!/usr/bin/env bash
# What a crew and its project used, from fleet's own monitoring: totals only,
# never the text of a conversation.
#
#   usage.sh [--days <n>] [--machine] <owner/repo>
#
# It reads this user's sessions in the repository. With --machine, for a
# project that is the agents' own setup, it reads every session on the
# machine, by context. --days is 1 to 90, 7 without it. Each line is a
# figure's name, whose it is, and its value, tab-separated. "none" means nothing
# was recorded: zero for a count, unknown for anything else.
#   0 every query answered
#   1 some did not: they are listed at the end
#   2 usage error
#   3 there is no monitoring to read, or it holds no Claude Code usage
set -euo pipefail

usage() { echo "usage: usage.sh [--days <n>] [--machine] <owner/repo>" >&2; exit 2; }
days=7 machine=false repo=
while [ $# -gt 0 ]; do
  case $1 in
    --days) [ $# -ge 2 ] || usage; days=$2; shift ;;
    --machine) machine=true ;;
    -*) usage ;;
    *) [ -z "$repo" ] || usage; repo=$1 ;;
  esac
  shift
done
[[ $days =~ ^[1-9][0-9]?$ ]] && [ "$days" -le 90 ] || usage
[[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage

me=$(id -un)
plan=$HOME/.config/fleet/crews/${repo,,}/crew.json
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

# The sessions counted: the repository's own, or all of them by context.
name=${repo#*/}
if [ "$machine" = true ]; then
  in='fleet_context!=""' by=fleet_context
else
  in="fleet_context=\"$me\",vcs_owner_name=~\"(?i)${repo%%/*}\",vcs_repository_name=~\"(?i)${name//./[.]}\"" by=vcs_repository_name
fi

# ask <metrics|logs> <order> <figure> <query>: one query, in the background.
ask() {
  {
    if [ "$1" = metrics ]; then
      timeout 45 gcx --context fleet metrics query "$4" -o json
    else
      timeout 45 gcx --context fleet logs metrics -d loki "$4" -o json
    fi >"$out/$2.json" 2>/dev/null &&
      jq -er --arg figure "$3" 'if .status != "success" then error("failed") else .data.result end
        | if . == [] then "\($figure)\t-\tnone" else .[]
            | "\($figure)\t\(.metric | del(.__name__) | [.[]] | if . == [] then "-" else join(" / ") end)\t\(.value[1] | tonumber | . * 1000 | round / 1000)" end' \
        "$out/$2.json" >"$out/$2.txt" 2>/dev/null
  } || echo "$3" >"$out/$2.failed"
}
metric() { ask metrics "$@" & }
log() { ask logs "$@" & }
grew() { echo "increase($1{$in${2:+,$2}}[${days}d] anchored)"; }
events() { echo "{service_name=\"claude-code\"} | $(sed 's/",/" | /g' <<<"$in") | event_name=\"$1\""; }
context='label_format sent=`{{ add .input_tokens .cache_read_tokens .cache_creation_tokens }}` | unwrap sent'

first=$(timeout 45 gcx --context fleet metrics query \
  "time() - min(min_over_time(timestamp(claude_code_token_usage_tokens_total)[${days}d:1h]))" -o json 2>/dev/null |
  jq -er '.data.result[0].value[1] | tonumber') || { echo "NO DATA: fleet's monitoring does not answer, or holds no Claude Code usage"; exit 3; }
echo "window	asked	$days days"
echo "window	with data	$(jq -n --argjson s "$first" '$s / 8640 | round / 10') days"

# What each bot used. A session is a bot's when Orca's plugin tags it with the
# bot, workers included, or when it ran in the bot's home.
seen="max_over_time(orca_agent_session_info{user_name=\"$me\",%s}[${days}d])"
# shellcheck disable=SC2059
bots="topk by (session_id) (1, max by (session_id, bot) (label_replace($(printf "$seen" 'orca_bot!=""'), \"bot\", \"\$1\", \"orca_bot\", \"(.+)\")) or on (session_id) max by (session_id, bot) (label_replace($(printf "$seen" 'orca_bot="",orca_workspace_kind="bot"'), \"bot\", \"\$1\", \"orca_workspace\", \"(.+)\")))"
metric 10 "bot value, USD" "sort_desc(sum by (bot) (increase(claude_code_cost_usage_USD_total{fleet_context=\"$me\"}[${days}d] anchored) * on (session_id) group_left (bot) $bots))"

metric 20 "value, USD" "sum by ($by) ($(grew claude_code_cost_usage_USD_total))"
metric 21 "value by model, USD" "sort_desc(sum by ($by, model) ($(grew claude_code_cost_usage_USD_total)))"
metric 22 "value by source, USD" "sort_desc(sum by ($by, query_source) ($(grew claude_code_cost_usage_USD_total)))"
metric 23 "input read from the cache, share" "sum by ($by) ($(grew claude_code_token_usage_tokens_total 'type="cacheRead"')) / sum by ($by) ($(grew claude_code_token_usage_tokens_total 'type=~"input|cacheRead|cacheCreation"'))"
metric 24 "sessions" "sum by ($by) ($(grew claude_code_session_count_total))"
metric 25 "commits" "sum by ($by) ($(grew claude_code_commit_count_total))"
metric 26 "pull requests" "sum by ($by) ($(grew claude_code_pull_request_count_total))"
metric 27 "agent hours" "sum by ($by) ($(grew claude_code_active_time_seconds_total 'type="cli"')) / 3600"
metric 28 "plan window used at most, share" "max by (fleet_context, window) (max_over_time(fleet_plan_used_ratio{provider=\"claude\"$([ "$machine" = true ] || echo ",fleet_context=\"$me\"")}[${days}d]))"
wait

# Loki's queries are the heavy ones: a few at a time.
log 40 "prompts" "sum by ($by) (count_over_time($(events user_prompt) [${days}d]))"
log 41 "model requests" "sum by ($by) (count_over_time($(events api_request) [${days}d]))"
log 42 "failed model requests" "sum by ($by) (count_over_time($(events api_error) [${days}d]))"
wait
log 43 "context per request, median tokens" "quantile_over_time(0.5, $(events api_request) | $context [${days}d]) by ($by)"
log 44 "context per request, 95th percentile" "quantile_over_time(0.95, $(events api_request) | $context [${days}d]) by ($by)"
log 45 "compactions" "sum by ($by, trigger) (count_over_time($(events compaction) [${days}d]))"
wait
log 46 "tool calls, by success" "sum by ($by, success) (count_over_time($(events tool_result) [${days}d]))"
log 47 "tool output, MB" "sort_desc(topk(8, sum by ($by, tool_name) (sum_over_time($(events tool_result) | unwrap tool_result_size_bytes [${days}d])) / 1e6))"
log 48 "context added by hooks, characters" "sum by ($by, hook_event) (sum_over_time($(events hook_execution_complete) | unwrap additional_context_chars [${days}d])) > 0"
wait
log 49 "tool calls refused, or answered by the owner" "sum by ($by, decision, source) (count_over_time($(events tool_decision) | (decision=\"reject\" or source=~\"user.*\") [${days}d]))"
log 50 "skill uses" "sort_desc(sum by (skill_name, invocation_trigger) (count_over_time({service_name=\"claude-code\"} | fleet_context=\"$me\" | event_name=\"skill_activated\" [${days}d])))"
wait

cat "$out"/*.txt 2>/dev/null || true
if [ -r "$plan" ]; then
  jq -r '.bots[] | "crew member\t\(.role)\t\(.name)"' "$plan"
else
  echo "crew member	-	none: no crew plan for $repo"
fi
if [ -s "$out/50.txt" ]; then
  for skill in "$HOME"/.claude/skills/*/SKILL.md; do
    [ -r "$skill" ] || continue
    skill=$(basename "$(dirname "$skill")")
    jq -e --arg s "$skill" 'any(.data.result[]; .metric.skill_name == $s)' "$out/50.json" >/dev/null || echo "installed skill not used	$me	$skill"
  done
fi
if compgen -G "$out/*.failed" >/dev/null; then
  sed 's/^/FAILED: /' "$out"/*.failed
  exit 1
fi
