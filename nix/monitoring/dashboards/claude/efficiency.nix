# Where usage could go further: what a result costs, how the context grows,
# and what fills it without need.
{ lib, d, c, ... }:

let
  apiReq = c.events "api_request" + '' | model=~"$model"'';
  ctxTokens = ''label_format ctx_tokens=`{{ add .input_tokens .cache_read_tokens .cache_creation_tokens }}` | unwrap ctx_tokens'';
  count = name: range: "sum(count_over_time(${c.events name} [${range}]))";
in
d.dashboard {
  uid = "claude-efficiency";
  time = "now-7d";
  refresh = "1m";
  title = "Claude Code · Efficiency";
  description = "What a result costs, how the agents' context grows, and what fills it without need.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.vars;
  panels = [
    (d.text {
      content = ''
        **Reading this page.** Every figure here is a lever on the plan's limits. *Requests per prompt* rising means agents loop longer before answering. *Context per request* near the model's window means compactions, slower and costlier turns: start fresh sessions for new tasks. *Large tool output* and *hook context* are tokens paid on every later request of the session: trim the command, narrow the search, or slim the hook. A low *cache read* share (Usage page) means context is rebuilt instead of reused.
      '';
      h = 4;
    })

    (d.row "What a result costs")
    (d.stat {
      title = "Value per commit";
      description = c.valueNote;
      targets = [ (d.promInstant "${c.sumTotal "" (c.cost c.selModel)} / ${c.sumTotal "" (c.commits c.ctx)}" "") ];
      unit = "currencyUSD";
      decimals = 2;
      graph = false;
    })
    (d.stat {
      title = "Value per PR";
      description = c.valueNote;
      targets = [ (d.promInstant "${c.sumTotal "" (c.cost c.selModel)} / ${c.sumTotal "" (c.prs c.ctx)}" "") ];
      unit = "currencyUSD";
      decimals = 2;
      graph = false;
    })
    (d.stat {
      title = "Tokens per line changed";
      description = "All tokens over the lines the agents added or removed.";
      targets = [ (d.promInstant "${c.sumTotal "" (c.tokens c.selModel)} / ${c.sumTotal "" (c.lines c.ctx)}" "") ];
      unit = "short";
      graph = false;
    })
    (d.stat {
      title = "Requests per prompt";
      description = "Model requests for each of your prompts: how long the agent loops on its own.";
      targets = [ (d.lokiInstant "sum(count_over_time(${apiReq} [$__range])) / ${count "user_prompt" "$__range"}") ];
      decimals = 1;
      graph = false;
    })
    (d.stat {
      title = "Output per prompt";
      description = "Output tokens written for each of your prompts.";
      targets = [ (d.lokiInstant "sum(sum_over_time(${apiReq} | unwrap output_tokens [$__range])) / ${count "user_prompt" "$__range"}") ];
      unit = "short";
      graph = false;
    })
    (d.stat {
      title = "Subagent share";
      description = "Share of the tokens spent by agents that sessions started. Subagents keep the main context small, but each starts from scratch.";
      targets = [ (d.promInstant ''${c.sumTotal "" (c.tokens ''${c.selModel}, query_source="subagent"'')} / ${c.sumTotal "" (c.tokens c.selModel)}'' "") ];
      unit = "percentunit";
      graph = false;
    })
    ((d.timeseries {
      title = "Requests per prompt over time";
      targets = [ (d.loki "sum(count_over_time(${apiReq} [$__auto])) / ${count "user_prompt" "$__auto"}" // { legendFormat = "requests per prompt"; }) ];
      decimals = 1;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Value per line changed";
      description = c.valueNote;
      targets = [ (d.prom "${c.sumStep "" (c.cost c.selModel)} / ${c.sumStep "" (c.lines c.ctx)}" "value per line") ];
      unit = "currencyUSD";
      decimals = 3;
      w = 12;
    }) // c.every "5m")

    (d.row "Context")
    ((d.timeseries {
      title = "Context per request";
      description = "Tokens sent with each request (input and cache). Close to the model's window, Claude Code compacts the conversation.";
      targets = [
        (d.loki "quantile_over_time(0.5, ${apiReq} | ${ctxTokens} [$__auto]) by (model)" // { legendFormat = "median {{model}}"; })
        (d.loki "quantile_over_time(0.95, ${apiReq} | ${ctxTokens} [$__auto]) by (model)" // { legendFormat = "p95 {{model}}"; })
      ];
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Compactions";
      description = "Conversations summarized to fit the window: automatically, or with /compact.";
      targets = [ (d.loki "sum by (trigger) (count_over_time(${c.events "compaction"} [$__auto]))" // { legendFormat = "{{trigger}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 6;
    }) // c.every "1m")
    (d.stat {
      title = "Compaction";
      description = "Average context before and after a compaction over the time range.";
      targets = [
        (d.lokiInstant "avg(avg_over_time(${c.events "compaction"} | unwrap pre_tokens [$__range]))" // { legendFormat = "before"; })
        (d.lokiInstant "avg(avg_over_time(${c.events "compaction"} | unwrap post_tokens [$__range]))" // { legendFormat = "after"; })
      ];
      unit = "short";
      graph = false;
      textMode = "value_and_name";
      w = 6;
      h = 8;
    })
    (d.table {
      title = "Sessions with the largest context";
      description = "The largest request of each session. Click one to read it.";
      targets = [ (d.lokiInstant "topk(15, max by (session_id) (max_over_time(${apiReq} | ${ctxTokens} [$__range])))") ];
      transformations = [ { id = "organize"; options = { excludeByName.Time = true; renameByName = { session_id = "Session"; "Value #A" = "Largest request"; }; }; } ];
      sortBy = [{ displayName = "Largest request"; desc = true; }];
      overrides = [ (d.override "Session" { links = [ c.sessionLink ]; }) ];
      w = 12;
    })
    (d.table {
      title = "Sessions with most compactions";
      targets = [ (d.lokiInstant "topk(15, sum by (session_id) (count_over_time(${c.events "compaction"} [$__range])))") ];
      transformations = [ { id = "organize"; options = { excludeByName.Time = true; renameByName = { session_id = "Session"; "Value #A" = "Compactions"; }; }; } ];
      sortBy = [{ displayName = "Compactions"; desc = true; }];
      overrides = [ (d.override "Session" { links = [ c.sessionLink ]; }) ];
      w = 12;
    })

    (d.row "What fills the context")
    (d.bargauge {
      title = "Tool output, by tool";
      description = "Bytes the tools returned into the conversation over the time range; each byte is paid again on every later request until a compaction.";
      targets = [ (d.lokiInstant "sort_desc(sum by (tool_name) (sum_over_time(${c.events "tool_result"} | unwrap tool_result_size_bytes [$__range])))" // { legendFormat = "{{tool_name}}"; }) ];
      rows = true;
      unit = "decbytes";
      max = null;
      thresholds = d.oneColor "orange";
      w = 8;
      h = 9;
    })
    (d.bargauge {
      title = "Average output per call";
      targets = [ (d.lokiInstant "sort_desc(avg by (tool_name) (avg_over_time(${c.events "tool_result"} | unwrap tool_result_size_bytes [$__range])))" // { legendFormat = "{{tool_name}}"; }) ];
      rows = true;
      unit = "decbytes";
      max = null;
      thresholds = d.oneColor "orange";
      w = 8;
      h = 9;
    })
    (d.bargauge {
      title = "Context added by hooks";
      description = "Characters hooks injected into the conversation (additionalContext and system messages), by hook event.";
      targets = [ (d.lokiInstant "sort_desc(sum by (hook_event) (sum_over_time(${c.events "hook_execution_complete"} | unwrap additional_context_chars [$__range])) > 0)" // { legendFormat = "{{hook_event}}"; }) ];
      rows = true;
      unit = "short";
      max = null;
      thresholds = d.oneColor "purple";
      w = 8;
      h = 9;
    })
    (d.table {
      title = "Largest tool outputs";
      description = "The single calls that returned the most. Often a log, a lockfile or a broad search worth narrowing.";
      targets = [ (d.lokiInstant "topk(30, max by (tool_name, tool_parameters, session_id) (max_over_time(${c.events "tool_result"} | unwrap tool_result_size_bytes [$__range])))") ];
      transformations = [{
        id = "organize";
        options = {
          excludeByName.Time = true;
          indexByName = { tool_name = 0; "Value #A" = 1; tool_parameters = 2; session_id = 3; };
          renameByName = { tool_name = "Tool"; "Value #A" = "Bytes"; tool_parameters = "Call"; session_id = "Session"; };
        };
      }];
      sortBy = [{ displayName = "Bytes"; desc = true; }];
      overrides = [
        (d.override "Bytes" { unit = "decbytes"; })
        (d.override "Session" { links = [ c.sessionLink ]; })
      ];
      w = 24;
      h = 10;
    })
  ];
}
