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

# When Orca cannot say, fleet.plan.up is 0 for provider "orca", so the
# "Plan usage not updating" alert sees it instead of a gap.
down() {
  echo "$1" >&2
  send "$(jq -nc --arg ctx "$FLEET_CONTEXT" --arg now "$(date +%s%N)" '
    def attr(k; v): {key: k, value: {stringValue: v}};
    {resourceMetrics: [{
      resource: {attributes: [attr("service.name"; "fleet-plan-usage"), attr("fleet.context"; $ctx)]},
      scopeMetrics: [{scope: {name: "fleet"}, metrics: [{name: "fleet.plan.up", unit: "", gauge: {dataPoints: [
        {asDouble: 0, timeUnixNano: $now, attributes: [attr("provider"; "orca"), attr("plan"; "unknown")]}]}}]}]
    }]}')"
  exit 0
}

out=$(orca account list --json 2>/dev/null) || down "orca account list failed; is orca-serve-$FLEET_CONTEXT up?"
jq -e '.ok' <<<"$out" >/dev/null || down "orca account list: $(jq -c '.error // .' <<<"$out")"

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
    }]}' <<<"$out")

send "$payload"
