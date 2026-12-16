# The first stop: how much of the plan is used and where it is heading, and
# what the agents did over the time range.
{ lib, d, c, s, ... }:

let
  plan = m: "${m}{${c.ctx}}";
  # Claude's windows only: other providers in Orca have windows too.
  byWin = m: win: ''max by (fleet_context) (${m}{${c.ctx}, provider="claude", window="${win}"})'';
  # Where a window's use ends at the current pace: the share used divided
  # by the share of the window already gone.
  pace = win: "${byWin "fleet_plan_used_ratio" win} / clamp_min(1 - (${byWin "fleet_plan_resets_at_seconds" win} - time()) / (${byWin "fleet_plan_window_minutes" win} * 60), 0.02) * 100";
  noRepo = q: ''label_replace(${q}, "vcs_repository_name", "(no repository)", "vcs_repository_name", "")'';
in
d.dashboard {
  uid = "claude-overview";
  title = "Claude Code";
  description = "The plan's limits and where they are heading, and what the agents did over the time range.";
  tags = [ "claude" ];
  links = c.links ++ d.tagLinks "fleet";
  variables = c.varsNoModel;
  annotations = s.annotations { pages = "claude"; name = "Claude incidents"; };
  panels = [
    (s.status { pages = ".*"; h = 3; })
    (d.row "Plan")
    (d.bargauge {
      title = "Plan used";
      description = "Share of each window of the subscription used, as Orca reads it: the 5-hour session, the week, and the per-model weeks.";
      targets = [ (d.promInstant "max by (fleet_context, window) (${plan "fleet_plan_used_ratio"}) * 100" "{{fleet_context}} · {{window}}") ];
      thresholds = d.greenToRed 70 90;
      w = 8;
      h = 8;
    })
    (d.gauge {
      title = "Session pace";
      description = "Where the 5-hour window ends if you keep the pace since it started. Above 100% you hit the limit before it resets.";
      targets = [ (d.promInstant (pace "session") "{{fleet_context}}") ];
      max = 150;
      thresholds = d.greenToRed 80 100;
      w = 4;
      h = 8;
    })
    (d.gauge {
      title = "Week pace";
      description = "Where the weekly window ends if you keep the pace since it started. Above 100% you hit the limit before it resets.";
      targets = [ (d.promInstant (pace "weekly") "{{fleet_context}}") ];
      max = 150;
      thresholds = d.greenToRed 80 100;
      w = 4;
      h = 8;
    })
    ((d.stat {
      title = "Resets";
      description = "When the 5-hour and weekly windows reset, and the resets left: credits that clear a window early.";
      targets = [
        (d.promInstant "${byWin "fleet_plan_resets_at_seconds" "session"} - time()" "{{fleet_context}} session in")
        (d.promInstant "${byWin "fleet_plan_resets_at_seconds" "weekly"} - time()" "{{fleet_context}} week in")
        (d.promInstant "max by (fleet_context, plan) (${plan "fleet_plan_reset_credits"})" "{{fleet_context}} resets left ({{plan}})")
      ];
      unit = "dtdurations";
      graph = false;
      textMode = "value_and_name";
      w = 8;
      h = 8;
    }) // {
      fieldConfig = (d.fields { unit = "dtdurations"; thresholds = d.oneColor "blue"; noValue = "–"; overrides = [ (d.override "/resets left/" { unit = "none"; decimals = 0; }) ]; });
      options = (d.stat { title = ""; targets = [ ]; graph = false; textMode = "value_and_name"; }).options // { orientation = "horizontal"; };
    })
    (d.timeseries {
      title = "Plan used over time";
      targets = [ (d.prom "max by (fleet_context, window) (${plan "fleet_plan_used_ratio"}) * 100" "{{fleet_context}} · {{window}}") ];
      unit = "percent";
      max = 100;
      fill = 0;
      w = 24;
      thresholds = d.steps [ [ "transparent" null ] [ "red" 90 ] ];
      thresholdStyle = "dashed";
    })

    (d.row "Over the time range")
    (d.stat {
      title = "API value";
      description = c.valueNote;
      targets = [ (d.promInstant (c.orZero (c.sumTotal "" (c.cost c.sel))) "") ];
      unit = "currencyUSD";
      decimals = 2;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Tokens";
      description = "Input, output and cache tokens, every model.";
      targets = [ (d.promInstant (c.orZero (c.sumTotal "" (c.tokens c.sel))) "") ];
      unit = "short";
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Cache reads";
      description = "Share of the input that came from the prompt cache, which costs a tenth of fresh input and leaves more of the plan.";
      targets = [ (d.promInstant ''${c.sumTotal "" (c.tokens ''${c.sel}, type="cacheRead"'')} / ${c.sumTotal "" (c.tokens ''${c.sel}, type=~"input|cacheRead|cacheCreation"'')}'' "") ];
      unit = "percentunit";
      thresholds = d.redToGreen 0.6 0.8;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Sessions";
      targets = [ (d.promInstant (c.orZero (c.sumTotal "" (c.sessions c.sel))) "") ];
      decimals = 0;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Active time";
      description = "Yours typing in a session, and the agents' running tools and the model.";
      targets = [
        (d.promInstant (c.orZero (c.sumTotal "" (c.active ''${c.sel}, type="user"''))) "you")
        (d.promInstant (c.orZero (c.sumTotal "" (c.active ''${c.sel}, type="cli"''))) "agents")
      ];
      unit = "s";
      decimals = 0;
      graph = false;
      textMode = "value_and_name";
      w = 4;
    })
    (d.stat {
      title = "Shipped";
      targets = [
        (d.promInstant (c.orZero (c.sumTotal "" (c.commits c.ctx))) "commits")
        (d.promInstant (c.orZero (c.sumTotal "" (c.prs c.ctx))) "PRs")
        (d.promInstant (c.orZero (c.sumTotal "" (c.lines ''${c.ctx}, type="added"''))) "lines +")
        (d.promInstant (c.orZero (c.sumTotal "" (c.lines ''${c.ctx}, type="removed"''))) "lines −")
      ];
      decimals = 0;
      graph = false;
      textMode = "value_and_name";
      w = 4;
    })
    ((d.timeseries {
      title = "Tokens";
      targets = [ (d.prom (c.sumStep "type" (c.tokens c.sel)) "{{type}}") ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "API-equivalent value by model";
      description = c.valueNote;
      targets = [ (d.prom (c.sumStep "model" (c.cost c.sel)) "{{model}}") ];
      unit = "currencyUSD";
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    }) // c.every "1m")
    (d.bargauge {
      title = "Value by repository";
      targets = [ (d.promInstant "sort_desc(${noRepo (c.sumTotal "vcs_repository_name" (c.cost c.sel))})" "{{vcs_repository_name}}") ];
      unit = "currencyUSD";
      max = null;
      thresholds = d.oneColor "blue";
      w = 8;
    })
    (d.pie {
      title = "Tokens by context";
      targets = [ (d.promInstant (c.sumTotal "fleet_context" (c.tokens c.sel)) "{{fleet_context}}") ];
      w = 8;
    })
    (d.pie {
      title = "Tokens by source";
      description = "main: your sessions; subagent: agents they started; auxiliary: Claude Code's own small requests (titles, summaries).";
      targets = [ (d.promInstant (c.sumTotal "query_source" (c.tokens c.sel)) "{{query_source}}") ];
      w = 8;
    })
  ];
}
