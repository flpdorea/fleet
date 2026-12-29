# fleet-plan-usage - sends the context's subscription usage to the collector.
#
# Claude Code's own telemetry has no metric for the plan's limits (the
# 5-hour session, the weekly windows); Orca reads them for its usage bars
# and `orca account list` reports them. Every minute, this turns each
# provider's windows into OTLP gauges:
#
#   fleet.plan.used          share of the window used, 0 to 1
#                            (fleet_plan_used_ratio in Prometheus)
#   fleet.plan.resets_at     when the window resets (Unix seconds)
#   fleet.plan.window        the window's length (minutes)
#   fleet.plan.reset_credits resets left to clear a window early
#   fleet.plan.up            1 when Orca read the usage without error
#
# labelled provider, window and plan, with fleet.context on the resource.
# Packaged by the Nix module with writeShellApplication; needs
# FLEET_CONTEXT and FLEET_OTLP_ENDPOINT.

send() {
  curl -fsS --max-time 10 -X POST "$FLEET_OTLP_ENDPOINT/v1/metrics" \
    -H 'Content-Type: application/json' --data-binary "$1" >/dev/null \
    || echo "could not send the plan usage to $FLEET_OTLP_ENDPOINT" >&2
}

# Logs why there is no usage, or with no text that there is again. The timer
# runs every minute and an outage can last hours, so the same text is logged
# again only after an hour. The unit keeps the last one in RUNTIME_DIRECTORY;
# without it, every run logs.
note() {
  local last=${RUNTIME_DIRECTORY:-/dev/null}/problem now
  if [ -z "$1" ]; then
    # Says so only once it is cleared: otherwise every healthy run would.
    if [ -e "$last" ] && rm -f "$last" 2>/dev/null; then echo "Orca reports the plan usage again" >&2; fi
    return 0
  fi
  now=$(date +%s)
  if [ "$(cat "$last" 2>/dev/null)" = "$1" ] && [ $((now - $(stat -c %Y "$last" 2>/dev/null || echo 0))) -lt 3600 ]; then
    return 0
  fi
  echo "$1" >&2
  { printf '%s\n' "$1" >"$last"; } 2>/dev/null || true
}

# When Orca cannot say, fleet.plan.up is 0 for provider "orca", so the
# "Plan usage not updating" alert sees it instead of a gap.
down() {
  note "$1"
  send "$(jq -nc --arg ctx "$FLEET_CONTEXT" --arg now "$(date +%s%N)" '
    def attr(k; v): {key: k, value: {stringValue: v}};
    {resourceMetrics: [{
      resource: {attributes: [attr("service.name"; "fleet-plan-usage"), attr("fleet.context"; $ctx)]},
      scopeMetrics: [{scope: {name: "fleet"}, metrics: [{name: "fleet.plan.up", unit: "", gauge: {dataPoints: [
        {asDouble: 0, timeUnixNano: $now, attributes: [attr("provider"; "orca"), attr("plan"; "unknown")]}]}}]}]
    }]}')"
  exit 0
}

# The journal gets chosen fields of Orca's answer, never the answer itself: it
# lists the accounts. The error's text is free, and Orca does put an account's
# email in some, so mask in it whatever can be private. Accounts' bare names
# are only known from the answer: names finds them there.
# shellcheck disable=SC2016 # $names is jq's
masking='
  # Whole, and each word of three letters or more; a quota window has a name too.
  def names: [.result? | .. | objects | select(has("usedPercent") | not) | to_entries[]
      | select(.key | test("email|label|name|login|accountid|^id$"; "i")).value
      | strings | gsub("\\s+"; " ") | select(. != "") | ., (split("@")[0] | ., scan("\\w{3,}")) | select(test("\\w"))]
    | unique | sort_by(-length);
  def masked($names):
    # A crash can print a whole bundled file on one line.
    if length > 2000 then .[:2000] | sub("\\S*$"; "") else . end
    | reduce $names[] as $name (gsub("[\\s\\p{Cc}]+"; " ");
      gsub("(?<!\\w)" + ($name | gsub("(?<c>[^\\w\\s])"; "\\\(.c)")) + "(?!\\w)"; "[account]"; "i"))
    | gsub("[a-z][a-z0-9+.-]*://\\S+"; "[url]"; "i")
    | gsub("[^\\s\"<>(),;:=@]+(@|%40)[\\w-]+(\\.[\\w-]+)*"; "[email]")
    | gsub("@[\\w-]+"; "[account]")
    | gsub("\\b(?<k>bearer|basic) \\S+"; "\(.k) [token]"; "i")
    | gsub("(?<k>[\\w-]*(token|key|secret|password|cookie|authorization|credentials?))(\"?\\s*[=:]\\s*(token\\s+(?=\\S*[0-9]))?|\\s+(is\\s+)?(?=\\S*[0-9]))\\S+"; "\(.k)=[token]"; "i")
    | gsub("\\b(sk|gh[a-z]|github_pat|xox[a-z]|eyJ)[_-]?[\\w-]{6,}[\\w.-]*"; "[token]")
    | gsub("\"[^\"]*(\"|$)|“[^”]*(”|$)|(?<!\\w)\u0027.*?\u0027(?!\\w)"; "[quoted]")
    | gsub("(?<![\\w/.])[~.]*/[^\\s,;)]+"; "[path]")
    | gsub("(?=[\\w+/=.~-]*[0-9])[\\w+/=.~-]{20,}|[\\w+/=.~-]{40,}|\\b[A-Z0-9]{16,}\\b"; "[token]")
    | if length > 300 then .[:300] + "..." else . end;
  # A value of a fixed set, such as an error code.
  def tag: if type == "string" and test("^[A-Za-z][A-Za-z_-]{0,40}$") then . else "unknown" end;
'

# The error in Orca's answer, or else in what it wrote to stderr.
reason() {
  jq -er "$masking"' names as $names | .error | if type == "string" then masked($names)
    else select(has("code") or has("message")) | (.code | tag) + ": " + (.message | if type == "string" then masked($names) else "no message" end) end' <<<"$out" 2>/dev/null \
    || jq -Rser "$masking"' split("\n") | map(select(test("\\S")))
      | (map(select(test("^\\w*error\\b"; "i")))[0] // .[0] // empty) | masked([])' "$err" 2>/dev/null \
    || echo "no readable error"
}

# Without a file for stderr, go on without it.
err=$(mktemp) || err=/dev/null
trap '[ "$err" = /dev/null ] || rm -f "$err"' EXIT
status=0
out=$(orca account list --json 2>"$err") || status=$?
[ "$status" = 0 ] || down "orca account list failed (exit $status; is orca-serve-$FLEET_CONTEXT up?): $(reason)"
jq -e '.ok' <<<"$out" >/dev/null 2>&1 || down "orca account list answered without a reading: $(reason)"

now=$(date +%s%N)
payload=$(jq -c --arg ctx "$FLEET_CONTEXT" --arg now "$now" '
  def attr(k; v): {key: k, value: {stringValue: (v | tostring)}};
  def point(v; attrs): {asDouble: (v | tonumber), timeUnixNano: $now, attributes: attrs};
  def gauge(name; unit; points): {name: name, unit: unit, gauge: {dataPoints: points}};

  [.result.rateLimits // {} | to_entries[] | select(.value | type == "object")
   | .key as $provider | .value as $p
   | ($p.planType // "unknown") as $plan
   | {provider: $provider, plan: $plan, up: (if ($p.error == null and $p.status == "ok") then 1 else 0 end),
      credits: ($p.rateLimitResetCredits.availableCount // null),
      windows: [$p | to_entries[]
        | select(.value | type == "object" and has("usedPercent") and (.usedPercent != null))
        # sessionWindow -> session_window, fableWeekly -> fable_weekly
        | {name: (.key | gsub("(?<c>[A-Z])"; "_\(.c | ascii_downcase)")), w: .value}]}
   # Providers this context does not use have no plan and no window.
   # Claude stays, so a failed read of it still reports up = 0.
   | select(.plan != "unknown" or .windows != [] or .provider == "claude")
  ] as $providers

  | {resourceMetrics: [{
      resource: {attributes: [attr("service.name"; "fleet-plan-usage"), attr("fleet.context"; $ctx)]},
      scopeMetrics: [{scope: {name: "fleet"}, metrics: [
        gauge("fleet.plan.used"; "1";
          [$providers[] as $p | $p.windows[] | point(.w.usedPercent / 100;
            [attr("provider"; $p.provider), attr("plan"; $p.plan), attr("window"; .name)])]),
        gauge("fleet.plan.resets_at"; "s";
          [$providers[] as $p | $p.windows[] | select(.w.resetsAt != null) | point(.w.resetsAt / 1000 | floor;
            [attr("provider"; $p.provider), attr("plan"; $p.plan), attr("window"; .name)])]),
        gauge("fleet.plan.window"; "min";
          [$providers[] as $p | $p.windows[] | select(.w.windowMinutes != null) | point(.w.windowMinutes;
            [attr("provider"; $p.provider), attr("plan"; $p.plan), attr("window"; .name)])]),
        gauge("fleet.plan.reset_credits"; "";
          [$providers[] | select(.credits != null) | point(.credits; [attr("provider"; .provider), attr("plan"; .plan)])]),
        gauge("fleet.plan.up"; "";
          [$providers[] | point(.up; [attr("provider"; .provider), attr("plan"; .plan)])])
      ] | map(select(.gauge.dataPoints != []))}]
    }]}' <<<"$out" 2>/dev/null) || {
  # jq's own error would quote the answer.
  note "orca account list: its answer has another shape than expected"
  exit 1
}

# Why each provider sent as down has no usage.
problems=$(jq -r --argjson payload "$payload" "$masking"'
  [$payload.resourceMetrics[].scopeMetrics[].metrics[] | select(.name == "fleet.plan.up").gauge.dataPoints[]
    | select(.asDouble == 0).attributes[] | select(.key == "provider").value.stringValue] as $down
  | names as $names
  | (select($payload.resourceMetrics[].scopeMetrics[].metrics == [])
      | "Orca has no plan usage reading for this context"),
    (.result.rateLimits // {} | to_entries[] | select(.key | IN($down[])) | .key as $provider | .value as $p
      | ($p.usageMetadata // {}) as $meta
      | [($p.status | tag), ($meta.failureKind // empty | tag),
         ($meta.retryAtMs | numbers | "next try after \(. / 1000 | floor | todate)")]
      | "Orca could not read the \($provider | tag) usage (\(join(", "))): "
        + ($p.error | if type == "string" then masked($names) else "no error text" end))' <<<"$out" 2>/dev/null) \
  || problems="Orca could not read the plan usage, and its error has another shape than expected"
note "$problems"

send "$payload"
