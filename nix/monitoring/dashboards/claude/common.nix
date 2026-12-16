# What the Claude Code dashboards share: their variables, the label filters
# those set, and the ways to sum Claude Code's counters and events.
#
# Counters come from Prometheus, where every agent session is a series of
# its own that starts at zero (see nix/monitoring.nix): `increase(...
# anchored)` sums them without extrapolating. Per-request detail (latency,
# cache, compactions, tools) comes from the events in Loki, which keeps 30
# days against Prometheus's 90.
{ lib, d }:

rec {
  # Filters set by the variables.
  ctx = ''fleet_context=~"$context"'';
  repo = ''vcs_repository_name=~"$repo"'';
  model = ''model=~"$model"'';
  sel = "${ctx}, ${repo}";
  selModel = "${sel}, ${model}";

  tokens = f: "claude_code_token_usage_tokens_total{${f}}";
  cost = f: "claude_code_cost_usage_USD_total{${f}}";
  active = f: "claude_code_active_time_seconds_total{${f}}";
  sessions = f: "claude_code_session_count_total{${f}}";
  lines = f: "claude_code_lines_of_code_count_total{${f}}";
  commits = f: "claude_code_commit_count_total{${f}}";
  prs = f: "claude_code_pull_request_count_total{${f}}";
  edits = f: "claude_code_code_edit_tool_decision_total{${f}}";

  # Over the dashboard's whole time range, and per time bucket.
  total = m: "increase(${m}[$__range] anchored)";
  perStep = m: "increase(${m}[$__interval] anchored)";
  sumTotal = by: m: "sum${lib.optionalString (by != "") " by (${by})"} (${total m})";
  sumStep = by: m: "sum${lib.optionalString (by != "") " by (${by})"} (${perStep m})";
  # A total that is zero, not empty, when nothing happened.
  orZero = q: "(${q}) or vector(0)";

  # Claude Code's events in Loki: the stream, then one event type.
  stream = ''{service_name="claude-code", fleet_context=~"$context"}'';
  events = name: ''${stream} | event_name="${name}"'';

  # A note on what the "value" figures mean.
  valueNote = "Claude Code prices every request at the API list price. On a subscription that is not a bill: it is what the same work would cost through the API, a common measure of how much was used.";

  # The dashboards' bars at the top: plan, context, repository, model.
  vars = [
    (d.queryVar { name = "context"; label = "Context"; query = "label_values(claude_code_session_count_total, fleet_context)"; })
    (d.queryVar { name = "repo"; label = "Repository"; query = "label_values(claude_code_session_count_total, vcs_repository_name)"; })
    (d.queryVar { name = "model"; label = "Model"; query = "label_values(claude_code_token_usage_tokens_total, model)"; })
  ];
  varsNoModel = lib.take 2 vars;
  varsContext = lib.take 1 vars;

  links = d.tagLinks "claude";

  # Links from a session id to its conversation.
  sessionLink = {
    title = "Open the conversation";
    url = "/d/claude-conversations?var-session=\${__value.raw}&\${__url_time_range}&\${context:queryparam}";
  };

  # Bucketed panels: about 120 buckets over the time range, none shorter
  # than `i`. Not a fixed hour or day: Grafana aligns buckets to the step,
  # so the current hour or day would stay empty until it ends.
  every = i: { interval = i; maxDataPoints = 120; };
}
