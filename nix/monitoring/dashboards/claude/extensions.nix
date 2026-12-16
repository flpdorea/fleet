# Skills, plugins, hooks and MCP servers: which are used, which are not,
# and what each costs in time and context.
{ lib, d, c, ... }:

let
  skills = c.events "skill_activated";
  hooks = c.events "hook_execution_complete";
  mcp = c.events "mcp_server_connection";
in
d.dashboard {
  uid = "claude-extensions";
  time = "now-7d";
  refresh = "1m";
  title = "Claude Code · Skills, hooks and MCP";
  description = "Which skills, plugins, hooks and MCP servers are used, and what they cost in time and context.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.varsContext;
  panels = [
    (d.row "Skills")
    (d.bargauge {
      title = "Skills used";
      description = "Activations over the time range: by a slash command you typed, by Claude on its own, or by another skill.";
      targets = [ (d.lokiInstant "sort_desc(sum by (skill_name, invocation_trigger) (count_over_time(${skills} [$__range])))" // { legendFormat = "{{skill_name}} · {{invocation_trigger}}"; }) ];
      rows = true;
      unit = "short";
      max = null;
      thresholds = d.oneColor "orange";
      w = 12;
      h = 10;
    })
    ((d.timeseries {
      title = "Skill activations";
      targets = [ (d.loki "sum by (skill_name) (count_over_time(${skills} [$__auto]))" // { legendFormat = "{{skill_name}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      noValue = "None";
      w = 12;
      h = 10;
    }) // c.every "1m")
    (d.table {
      title = "Skills Claude picks on its own";
      description = "Share of each skill's activations that Claude chose without a slash command. A skill never picked on its own may need a sharper description; one picked too often, a narrower one.";
      targets = [
        (d.lokiInstant ''sum by (skill_name) (count_over_time(${skills} | invocation_trigger="claude-proactive" [$__range]))'')
        (d.lokiInstant "sum by (skill_name) (count_over_time(${skills} [$__range]))")
      ];
      transformations = [
        { id = "merge"; options = { }; }
        { id = "calculateField"; options = { mode = "binary"; binary = { left = "Value #A"; operator = "/"; right = "Value #B"; }; alias = "On its own"; }; }
        { id = "organize"; options = { excludeByName = { Time = true; "Value #A" = true; }; renameByName = { skill_name = "Skill"; "Value #B" = "Activations"; }; }; }
      ];
      overrides = [ (d.override "On its own" { unit = "percentunit"; "custom.cellOptions" = { type = "gauge"; mode = "basic"; }; min = 0; max = 1; }) ];
      sortBy = [{ displayName = "Activations"; desc = true; }];
      w = 12;
      h = 9;
    })
    (d.table {
      title = "Plugins loaded";
      targets = [ (d.lokiInstant "sum by (plugin_name, plugin_version, plugin_scope, marketplace_name) (count_over_time(${c.events "plugin_loaded"} [$__range]))") ];
      transformations = [ { id = "organize"; options = {
        excludeByName.Time = true;
        indexByName = { plugin_name = 0; "Value #A" = 1; marketplace_name = 2; plugin_scope = 3; plugin_version = 4; };
        renameByName = { plugin_name = "Plugin"; plugin_version = "Version"; plugin_scope = "Scope"; marketplace_name = "Marketplace"; "Value #A" = "Sessions"; };
      }; } ];
      overrides = [ (d.override "Plugin" { "custom.minWidth" = 180; }) ];
      w = 12;
      h = 9;
    })

    (d.row "Hooks")
    (d.table {
      title = "Hooks";
      description = "Each hook event's runs, time and the context its hooks added to the conversation.";
      targets = [
        (d.lokiInstant "sum by (hook_event) (count_over_time(${hooks} [$__range]))")
        (d.lokiInstant "quantile_over_time(0.95, ${hooks} | unwrap total_duration_ms [$__range]) by (hook_event)")
        (d.lokiInstant "sum by (hook_event) (sum_over_time(${hooks} | unwrap additional_context_chars [$__range]))")
        (d.lokiInstant "sum by (hook_event) (sum_over_time(${hooks} | unwrap num_blocking [$__range]))")
        (d.lokiInstant "sum by (hook_event) (sum_over_time(${hooks} | unwrap num_non_blocking_error [$__range]))")
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            renameByName = { hook_event = "Event"; "Value #A" = "Runs"; "Value #B" = "p95 time"; "Value #C" = "Context added"; "Value #D" = "Blocked"; "Value #E" = "Errors"; };
          };
        }
      ];
      overrides = [
        (d.override "p95 time" { unit = "ms"; })
        (d.override "Context added" { unit = "short"; })
        (d.override "Errors" { "custom.cellOptions".type = "color-text"; thresholds = d.greenToRed 1 5; })
      ];
      sortBy = [{ displayName = "Runs"; desc = true; }];
      w = 12;
      h = 9;
    })
    ((d.timeseries {
      title = "Hook time";
      description = "Time spent running hooks, by event. Hooks on PreToolUse and PostToolUse run on every tool call: slow ones slow every step.";
      targets = [ (d.loki "sum by (hook_event) (sum_over_time(${hooks} | unwrap total_duration_ms [$__auto]))" // { legendFormat = "{{hook_event}}"; }) ];
      unit = "ms";
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
      h = 9;
    }) // c.every "1m")

    (d.row "MCP servers")
    (d.table {
      title = "MCP connections";
      description = "Connections per server and how many failed.";
      targets = [
        (d.lokiInstant ''sum by (server_name, transport_type) (count_over_time(${mcp} | status="connected" [$__range]))'')
        (d.lokiInstant ''sum by (server_name, transport_type) (count_over_time(${mcp} | status="failed" [$__range]))'')
        (d.lokiInstant ''quantile_over_time(0.95, ${mcp} | status="connected" | unwrap duration_ms [$__range]) by (server_name, transport_type)'')
      ];
      transformations = [
        { id = "merge"; options = { }; }
        { id = "organize"; options = { excludeByName.Time = true; renameByName = { server_name = "Server"; transport_type = "Transport"; "Value #A" = "Connected"; "Value #B" = "Failed"; "Value #C" = "p95 connect"; }; }; }
      ];
      overrides = [
        (d.override "p95 connect" { unit = "ms"; })
        (d.override "Failed" { "custom.cellOptions".type = "color-text"; thresholds = d.greenToRed 1 3; })
      ];
      w = 12;
      h = 8;
    })
    (d.table {
      title = "MCP tools by tokens";
      description = "Tokens spent on requests made while an MCP tool was involved, by server and tool.";
      targets = [ (d.promTable ''${c.sumTotal "mcp_server_name, mcp_tool_name" (c.tokens ''${c.ctx}, mcp_server_name!=""'')}'') ];
      transformations = [ { id = "organize"; options = { excludeByName.Time = true; renameByName = { mcp_server_name = "Server"; mcp_tool_name = "Tool"; Value = "Tokens"; }; }; } ];
      sortBy = [{ displayName = "Tokens"; desc = true; }];
      w = 12;
      h = 8;
    })
  ];
}
