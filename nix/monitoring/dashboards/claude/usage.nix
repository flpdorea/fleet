# Where the tokens go: by model, source, effort, agent and skill, how well
# the prompt cache works, and which sessions used the most.
{ lib, d, c, ... }:

let
  cacheShare = f: ''${c.sumStep "" (c.tokens ''${f}, type="cacheRead"'')} / ${c.sumStep "" (c.tokens ''${f}, type=~"input|cacheRead|cacheCreation"'')}'';
  apiReq = c.events "api_request" + " | model=~\"$model\"";
in
d.dashboard {
  uid = "claude-usage";
  time = "now-7d";
  refresh = "1m";
  title = "Claude Code · Usage";
  description = "Where the tokens go, how well the prompt cache works, and the sessions that used the most.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.vars;
  panels = [
    (d.row "Tokens")
    ((d.timeseries {
      title = "Tokens by model";
      targets = [ (d.prom (c.sumStep "model" (c.tokens c.selModel)) "{{model}}") ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Tokens by source";
      description = "main: your sessions; subagent: the agents they start; auxiliary: Claude Code's own small requests.";
      targets = [ (d.prom (c.sumStep "query_source" (c.tokens c.selModel)) "{{query_source}}") ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    }) // c.every "1m")
    (d.bargauge {
      title = "Tokens by effort";
      targets = [ (d.promInstant "sort_desc(${c.sumTotal "effort" (c.tokens c.selModel)})" "{{effort}}") ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "purple";
      w = 6;
    })
    (d.bargauge {
      title = "Tokens by subagent";
      description = "Agents started with the Task tool, by type.";
      targets = [ (d.promInstant ''sort_desc(${c.sumTotal "agent_name" (c.tokens ''${c.selModel}, agent_name!=""'')})'' "{{agent_name}}") ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "blue";
      w = 6;
    })
    (d.bargauge {
      title = "Tokens by skill";
      targets = [ (d.promInstant ''sort_desc(${c.sumTotal "skill_name" (c.tokens ''${c.selModel}, skill_name!=""'')})'' "{{skill_name}}") ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "orange";
      w = 6;
    })
    (d.bargauge {
      title = "Tokens by plugin and MCP server";
      targets = [
        (d.promInstant ''sort_desc(${c.sumTotal "plugin_name" (c.tokens ''${c.selModel}, plugin_name!=""'')})'' "plugin {{plugin_name}}")
        (d.promInstant ''sort_desc(${c.sumTotal "mcp_server_name" (c.tokens ''${c.selModel}, mcp_server_name!=""'')})'' "MCP {{mcp_server_name}}")
      ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "green";
      w = 6;
    })

    (d.row "Prompt cache")
    ((d.timeseries {
      title = "Cache reads";
      description = "Share of the input read from the prompt cache. Cache reads cost a tenth of fresh input; a falling line means context is being rebuilt (switching models, editing CLAUDE.md, long pauses past the cache's life).";
      targets = [ (d.prom (cacheShare c.selModel) "cache reads") ];
      unit = "percentunit";
      max = 1;
      w = 8;
      thresholds = d.redToGreen 0.6 0.8;
      thresholdStyle = "area";
    }) // c.every "1m")
    ((d.timeseries {
      title = "Cache writes: 5 minutes or 1 hour";
      description = "Tokens written to the cache, by how long it keeps them. 1-hour writes cost more but survive longer pauses.";
      targets = [
        (d.loki ''sum (sum_over_time(${apiReq} | unwrap cache_creation_5m_tokens [$__auto]))'' // { legendFormat = "5 minutes"; })
        (d.loki ''sum (sum_over_time(${apiReq} | unwrap cache_creation_1h_tokens [$__auto]))'' // { legendFormat = "1 hour"; })
      ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 8;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Output per input";
      description = "Output tokens for every 100 input tokens (cache included). Low means the agents read much more than they write: large files, long logs, wide searches.";
      targets = [ (d.prom ''${c.sumStep "" (c.tokens ''${c.selModel}, type="output"'')} / ${c.sumStep "" (c.tokens ''${c.selModel}, type=~"input|cacheRead|cacheCreation"'')} * 100'' "output per 100 input") ];
      w = 8;
      decimals = 2;
    }) // c.every "1m")

    (d.row "Sessions")
    (d.table {
      title = "Heaviest sessions";
      description = "The sessions that used the most over the time range. Click one to read it.";
      targets = [
        (d.promTable "topk(25, ${c.sumTotal "session_id, fleet_context, vcs_repository_name" (c.tokens c.selModel)})")
        (d.promTable "${c.sumTotal "session_id, fleet_context, vcs_repository_name" (c.cost c.selModel)}")
        (d.promTable ''${c.sumTotal "session_id, fleet_context, vcs_repository_name" (c.tokens ''${c.selModel}, type="output"'')}'')
        (d.promTable ''${c.sumTotal "session_id, fleet_context, vcs_repository_name" (c.tokens ''${c.selModel}, query_source="subagent"'')}'')
      ];
      transformations = [
        { id = "merge"; options = { }; }
        { id = "filterByValue"; options = { type = "include"; match = "any"; filters = [{ fieldName = "Value #A"; config = { id = "greater"; options.value = 0; }; }]; }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            indexByName = { session_id = 0; fleet_context = 1; vcs_repository_name = 2; "Value #A" = 3; "Value #C" = 4; "Value #D" = 5; "Value #B" = 6; };
            renameByName = { session_id = "Session"; fleet_context = "Context"; vcs_repository_name = "Repository"; "Value #A" = "Tokens"; "Value #B" = "API value"; "Value #C" = "Output"; "Value #D" = "Subagents"; };
          };
        }
      ];
      sortBy = [{ displayName = "Tokens"; desc = true; }];
      overrides = [
        (d.override "API value" { unit = "currencyUSD"; decimals = 2; })
        (d.override "Session" { links = [ c.sessionLink ]; })
        (d.override "/Tokens|Output|Subagents/" { "custom.cellOptions" = { type = "gauge"; mode = "basic"; valueDisplayMode = "text"; }; color = { mode = "continuous-BlYlRd"; }; })
      ];
      w = 24;
      h = 12;
    })
    ((d.timeseries {
      title = "Tokens per session";
      description = "Average tokens of the sessions active in each hour.";
      targets = [ (d.prom "${c.sumStep "" (c.tokens c.selModel)} / count(count by (session_id) (${c.perStep (c.tokens c.selModel)} > 0))" "tokens per session") ];
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Sessions started";
      description = "fresh: new; resume and continue: an earlier conversation picked up again.";
      targets = [ (d.prom (c.sumStep "start_type" (c.sessions c.sel)) "{{start_type}}") ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 12;
    }) // c.every "1m")
  ];
}
