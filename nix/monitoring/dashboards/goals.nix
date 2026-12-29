# fleet's goals (docs/goals.md) against their targets: one tile per goal that
# can be measured here, green when met and red when missed. A target changed
# there changes here, in the same pull request.
#
# Usage comes from Claude Code's metrics and events. What GitHub knows, and
# who is in the crew, comes from nix/github-stats.sh, every 15 minutes: more
# than Prometheus looks back, hence `last`.
{ lib, d, c, ... }:

let
  # Whatever the case: a crew plan keeps the name as its owner typed it.
  repo = ''vcs_repository_name=~"(?i)$repo"'';
  last = m: f: "last_over_time(${m}{${repo}${lib.optionalString (f != "") ", ${f}"}}[1h])";
  # One value, whichever contexts have a crew for the repository.
  one = q: "max(${q})";

  # The crew's bots, and each one's sessions, labelled `bot` and `role`. A
  # session is a bot's when Orca's plugin tags it with the bot, workers
  # included, or when it ran in the bot's home.
  # A bot whose role just changed has both for an hour: count it once.
  members = "topk by (bot) (1, max by (bot, role) (last_over_time(fleet_crew_bot{${repo}}[1h] @ end())))";
  seen = f: "max_over_time(orca_agent_session_info{${f}}[$__range] @ end())";
  named = label: q: ''max by (session_id, bot) (label_replace(${q}, "bot", "$1", "${label}", "(.+)"))'';
  sessions = lib.concatStrings [
    "topk by (session_id) (1, "
    (named "orca_bot" (seen ''orca_bot!=""''))
    " or on (session_id) "
    (named "orca_workspace" (seen ''orca_bot="", orca_workspace_kind="bot"''))
    ")"
  ];
  crewSessions = "(${sessions} * on (bot) group_left (role) ${members})";
  # f narrows the roles counted, as in ', role!="builder"'.
  ofCrew = f: cost: "sum(sum by (role) (${c.total cost} * on (session_id) group_left (bot, role) ${crewSessions}) * on (role) group_left () group by (role) (last_over_time(fleet_crew_bot{${repo}${f}}[1h] @ end())))";

  # Everything spent on the project: the sessions in its repository, and the
  # crew's own chats, which run in no repository.
  value = "(sum(${c.total (c.cost repo)}) + (${ofCrew "" (c.cost ''vcs_repository_name=""'')} or vector(0)))";

  events = name: ''{service_name="claude-code"} | ${repo} | event_name="${name}"'';
  sent = ''label_format sent=`{{ add .input_tokens .cache_read_tokens .cache_creation_tokens }}` | unwrap sent'';
  count = q: range: "sum(count_over_time(${q} [${range}]))";
  # $__range_s is the dashboard's range in seconds.
  days = "($__range_s / 86400)";
  # Zero when the repository's agents were at work and there was none of q;
  # nothing when they weren't, so that no data doesn't read as a goal met.
  orZero = q: "(${q} or ${count (events "api_request") "$__range"} * 0)";

  # No figure is below zero, so the first color only shows without data: a
  # goal nobody could measure is neither met nor missed.
  atMost = target: d.steps [ [ "#4a4d55" null ] [ "green" 0 ] [ "red" target ] ];
  atLeast = target: d.steps [ [ "#4a4d55" null ] [ "red" 0 ] [ "green" target ] ];
  # In a trend, only the target is drawn.
  line = target: d.steps [ [ "green" null ] [ "red" target ] ];
  goal = args: d.stat ({ w = 6; graph = false; colorMode = "background"; noValue = "No data"; } // args);
  # A trend with its target drawn as a line.
  trend = args: d.timeseries ({ w = 8; thresholdStyle = "line"; colorMode = "palette-classic"; } // args);
in
d.dashboard {
  uid = "fleet-goals";
  time = "now-7d";
  refresh = "5m";
  title = "Goals";
  description = "What fleet should achieve (docs/goals.md), and whether it does.";
  tags = [ "fleet" ];
  links = d.tagLinks "fleet";
  variables = [
    (d.queryVar { name = "repo"; label = "Repository"; query = "label_values(claude_code_session_count_total, vcs_repository_name)"; multi = false; includeAll = false; }
      // { current = { text = "fleet"; value = "fleet"; }; })
  ];
  panels = [
    (d.text {
      content = ''
        Green meets its goal in [docs/goals.md](https://github.com/flpdorea/fleet/blob/main/docs/goals.md), red misses it, gray has no data. The targets are fleet's: for another repository, read the values, not the colors. Usage covers the time range above. GitHub's figures need a [crew](https://github.com/flpdorea/fleet/blob/main/docs/bots.md) for the repository.
      '';
      h = 4;
    })

    (d.row "Work quality and setup")
    (goal {
      title = "main ≥ 98%";
      description = "Share of the nix workflow's runs that passed, among its last 100 on the default branch.";
      targets = [ (d.promInstant (one (last "fleet_github_workflow_passed_ratio" ''workflow="nix"'')) "") ];
      unit = "percentunit";
      decimals = 1;
      thresholds = atLeast 0.98;
    })
    (goal {
      title = "Fixes ≤ 10%";
      description = "Pull requests merged in the last 30 days whose title says fix or revert. An upper bound: the goal only counts fixes to something merged the week before, which takes reading them.";
      targets = [ (d.promInstant (one (last "fleet_github_pulls_fixes_ratio" "")) "") ];
      unit = "percentunit";
      decimals = 0;
      thresholds = atMost 0.1001;
    })
    (goal {
      title = "Open alerts = 0";
      description = "Open Dependabot and secret scanning alerts on GitHub. The goal gives each a day; this turns red at once.";
      targets = [ (d.promInstant "sum(max by (kind) (${last "fleet_github_alerts_open" ""}))" "") ];
      decimals = 0;
      thresholds = atMost 1;
    })
    (goal {
      title = "Updates work";
      description = "Whether the last run of the packages workflow passed. It opens a pull request for each new release of a pinned package; the goal also wants those merged within two weeks, which the review wait shows.";
      targets = [ (d.promInstant (one (last "fleet_github_workflow_last" ''workflow="packages"'')) "") ];
      mappings = d.valueMappings { "0" = [ "Failing" "red" ]; "1" = [ "Working" "green" ]; };
      thresholds = atLeast 1;
    })

    (d.row "Flow and autonomy")
    (goal {
      title = "Review wait ≤ 3 d";
      description = "How long the oldest pull request that is ready for review has waited, now.";
      targets = [ (d.promInstant (one (last "fleet_github_pulls_ready_age_seconds" "")) "") ];
      unit = "s";
      decimals = 1;
      thresholds = atMost 259200;
    })
    (goal {
      title = "Idle draft ≤ 30 d";
      description = "How long the most neglected draft has been untouched, now.";
      targets = [ (d.promInstant (one (last "fleet_github_pulls_draft_idle_seconds" "")) "") ];
      unit = "s";
      decimals = 1;
      thresholds = atMost 2592000;
    })
    (goal {
      title = "To merge ≤ 1 day";
      description = "Median time from opened to merged, of the last 100 pull requests merged within 30 days.";
      targets = [ (d.promInstant (one (last "fleet_github_pulls_merge_time_seconds" "")) "") ];
      unit = "s";
      decimals = 1;
      thresholds = atMost 86400;
    })
    (goal {
      title = "Prompts ≤ 2/day";
      description = "Tool calls that stopped for the owner's permission, per day of the time range. Questions asked with AskUserQuestion don't count. Too low when monitoring is younger than the range.";
      targets = [ (d.lokiInstant ''${orZero (count ''${events "tool_decision"} | source=~"user.*" | tool_name!="AskUserQuestion"'' "$__range")} / ${days}'') ];
      decimals = 1;
      thresholds = atMost 2.01;
    })

    (d.row "Token use")
    (goal {
      title = "Per PR ≤ 10 USD";
      description = "Everything spent on the repository over the time range, the crew's own chats included, divided by the pull requests merged in it. ${c.valueNote} Too high while the range starts before GitHub's figures do.";
      targets = [ (d.promInstant "${value} / (max(max_over_time(fleet_github_pulls_merged{${repo}}[$__range])) - min(min_over_time(fleet_github_pulls_merged{${repo}}[$__range])) > 0)" "") ];
      unit = "currencyUSD";
      decimals = 2;
      thresholds = atMost 10.01;
    })
    (goal {
      title = "Context ≤ 150k";
      description = "Tokens the median request sends (input and cache).";
      targets = [ (d.lokiInstant "quantile_over_time(0.5, ${events "api_request"} | ${sent} [$__range]) by (vcs_repository_name)") ];
      decimals = 0;
      thresholds = atMost 150001;
    })
    (goal {
      title = "Cached ≥ 90%";
      description = "Share of the input read from the prompt cache.";
      targets = [ (d.promInstant ''sum(${c.total (c.tokens ''${repo}, type="cacheRead"'')}) / sum(${c.total (c.tokens ''${repo}, type=~"input|cacheRead|cacheCreation"'')})'' "") ];
      unit = "percentunit";
      decimals = 1;
      thresholds = atLeast 0.9;
    })
    (goal {
      title = "Watchers ≤ 15%";
      description = "The share of everything spent on the repository that went to the crew's bots that build nothing: every one but the builder.";
      targets = [ (d.promInstant ''${ofCrew '', role!="builder"'' (c.cost "")} / ${value}'' "") ];
      unit = "percentunit";
      decimals = 1;
      thresholds = atMost 0.1501;
    })

    (d.row "Machine and tools")
    (goal {
      title = "Disk / < 85%";
      description = "How full the machine's disk is, now.";
      targets = [ (d.promInstant ''100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})'' "") ];
      unit = "percent";
      decimals = 1;
      thresholds = atMost 85;
    })
    (goal {
      title = "OOMs = 0";
      description = "Processes the kernel killed for lack of memory.";
      targets = [ (d.promInstant "sum(increase(node_vmstat_oom_kill[$__range]))" "") ];
      decimals = 0;
      thresholds = atMost 1;
    })
    (goal {
      title = "Tool fails ≤ 5%";
      description = "Share of the agents' tool calls that failed.";
      targets = [ (d.lokiInstant ''${orZero (count ''${events "tool_result"} | success="false"'' "$__range")} / ${count (events "tool_result") "$__range"}'') ];
      unit = "percentunit";
      decimals = 1;
      thresholds = atMost 0.0501;
    })

    (d.row "Over time")
    ((trend {
      title = "Context of the median request";
      description = "The line is the goal.";
      targets = [ (d.loki "quantile_over_time(0.5, ${events "api_request"} | ${sent} [$__auto]) by (vcs_repository_name)" // { legendFormat = "median"; }) ];
      thresholds = line 150000;
      legend = "hidden";
    }) // c.every "15m")
    ((trend {
      title = "Value spent";
      description = "In the repository's sessions. ${c.valueNote}";
      targets = [ (d.prom (c.sumStep "" (c.cost repo)) "value") ];
      unit = "currencyUSD";
      draw = "bars";
      fill = 80;
      thresholdStyle = "off";
      legend = "hidden";
    }) // c.every "1h")
    (trend {
      title = "Pull requests merged";
      description = "Since fleet started counting them.";
      targets = [ (d.prom "max(last_over_time(fleet_github_pulls_merged{${repo}}[1h])) - scalar(min(min_over_time(fleet_github_pulls_merged{${repo}}[$__range] @ end())))" "merged") ];
      decimals = 0;
      thresholdStyle = "off";
      lineInterpolation = "stepAfter";
      legend = "hidden";
    })
    (trend {
      title = "Longest wait for review";
      description = "The line is the goal.";
      targets = [ (d.prom (one (last "fleet_github_pulls_ready_age_seconds" "")) "oldest") ];
      unit = "s";
      thresholds = line 259200;
      legend = "hidden";
    })
    (trend {
      title = "Workflows on the default branch";
      description = "Share of each workflow's runs that passed, in the last 100.";
      targets = [ (d.prom "max by (workflow) (${last "fleet_github_workflow_passed_ratio" ""})" "{{workflow}}") ];
      unit = "percentunit";
      max = 1;
      fill = 0;
      thresholdStyle = "off";
    })
    (trend {
      title = "Disk /";
      description = "The line is the goal.";
      targets = [ (d.prom ''100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})'' "used") ];
      unit = "percent";
      max = 100;
      thresholds = line 85;
      legend = "hidden";
    })
    (trend {
      title = "Time to merge";
      description = "The median of the last 30 days. The line is the goal.";
      targets = [ (d.prom (one (last "fleet_github_pulls_merge_time_seconds" "")) "median") ];
      unit = "s";
      thresholds = line 86400;
      legend = "hidden";
    })
    ((trend {
      title = "Input from the cache";
      description = "The line is the goal: above it is met.";
      targets = [ (d.prom ''sum(${c.perStep (c.tokens ''${repo}, type="cacheRead"'')}) / sum(${c.perStep (c.tokens ''${repo}, type=~"input|cacheRead|cacheCreation"'')})'' "from the cache") ];
      unit = "percentunit";
      max = 1;
      thresholds = line 0.9;
      legend = "hidden";
    }) // c.every "1h")
    ((trend {
      title = "Tool calls that failed";
      description = "The line is the goal.";
      targets = [ (d.loki ''${count ''${events "tool_result"} | success="false"'' "$__auto"} / ${count (events "tool_result") "$__auto"}'' // { legendFormat = "failed"; }) ];
      unit = "percentunit";
      thresholds = line 0.05;
      legend = "hidden";
    }) // c.every "1h")

    (d.text {
      title = "Not on this page";
      content = ''
        Elsewhere: the plan's week in [Claude Code](/d/claude-overview), critical alerts in [Alerting](/alerting/list), unused skills in [Skills, hooks and MCP](/d/claude-extensions).

        In the crew's weekly report, because someone has to look: proof in pull requests, backups, workarounds, nothing private made public, public ports.
      '';
      h = 6;
    })
  ];
}
