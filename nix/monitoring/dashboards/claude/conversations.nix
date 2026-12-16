# One session, read back: what you asked, what the agent answered, every
# tool call and the raw API bodies, with its traces.
{ lib, d, c, ... }:

let
  sessionSel = ''session_id=~"''${session:regex}.*"'';
  convo = ''${c.stream} | ${sessionSel} | event_name=~"^(user_prompt|assistant_response|tool_result|tool_decision|api_error|compaction|skill_activated|subagent_completed)$"'';
  line = builtins.concatStringsSep "" [
    ''{{ if eq .event_name "user_prompt" }}YOU · {{ .prompt }}''
    ''{{ else if eq .event_name "assistant_response" }}CLAUDE · {{ .response }}''
    ''{{ else if eq .event_name "tool_result" }}TOOL {{ .tool_name }}{{ if eq .success "false" }} FAILED{{ end }} · {{ .duration_ms }} ms · {{ .tool_result_size_bytes }} B · {{ .tool_parameters }}''
    ''{{ else if eq .event_name "tool_decision" }}{{ if eq .decision "reject" }}REJECTED{{ else }}ALLOWED{{ end }} {{ .tool_name }} by {{ .source }}''
    ''{{ else if eq .event_name "api_error" }}API ERROR {{ .status_code }} · {{ .error }}''
    ''{{ else if eq .event_name "compaction" }}COMPACTED {{ .trigger }} · {{ .pre_tokens }} -> {{ .post_tokens }} tokens''
    ''{{ else if eq .event_name "skill_activated" }}SKILL {{ .skill_name }} ({{ .invocation_trigger }})''
    ''{{ else if eq .event_name "subagent_completed" }}SUBAGENT {{ .agent_type }} done · {{ .total_tool_uses }} tools · {{ .duration_ms }} ms''
    ''{{ end }}''
  ];
in
d.dashboard {
  uid = "claude-conversations";
  title = "Claude Code · Conversations";
  description = "Read a session back: prompts, answers, tool calls, errors, raw API bodies and traces.";
  tags = [ "claude" ];
  links = c.links;
  time = "now-24h";
  variables = c.varsContext ++ [ (d.textboxVar { name = "session"; label = "Session (id or its start)"; }) ];
  panels = [
    (d.table {
      title = "Sessions";
      description = "Sessions in the time range. Click one to read it below.";
      targets = [
        (d.lokiInstant "sum by (session_id, fleet_context) (count_over_time(${c.events "user_prompt"} [$__range]))")
        (d.lokiInstant "sum by (session_id, fleet_context) (count_over_time(${c.events "tool_result"} [$__range]))")
        (d.lokiInstant "sum by (session_id, fleet_context) (sum_over_time(${c.events "api_request"} | unwrap output_tokens [$__range]))")
        (d.lokiInstant "sum by (session_id, fleet_context) (sum_over_time(${c.events "api_request"} | unwrap cost_usd [$__range]))")
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            indexByName = { session_id = 0; fleet_context = 1; "Value #A" = 2; "Value #B" = 3; "Value #C" = 4; "Value #D" = 5; };
            renameByName = { session_id = "Session"; fleet_context = "Context"; "Value #A" = "Prompts"; "Value #B" = "Tool calls"; "Value #C" = "Output tokens"; "Value #D" = "API value"; };
          };
        }
      ];
      sortBy = [{ displayName = "Output tokens"; desc = true; }];
      overrides = [
        (d.override "Session" { links = [ c.sessionLink ]; })
        (d.override "API value" { unit = "currencyUSD"; decimals = 2; })
      ];
      w = 24;
      h = 8;
    })
    (d.logs {
      title = "Conversation";
      description = "Oldest first. Expand a line for every attribute of the event.";
      targets = [ (d.loki ''${convo} | line_format `${line}`'') ];
      newestFirst = false;
      h = 22;
    })
    (d.logs {
      title = "API bodies";
      description = "Each request (the whole conversation sent) and response, as the API saw them, truncated at 60 KB.";
      targets = [ (d.loki ''${c.stream} | ${sessionSel} | event_name=~"^(api_request_body|api_response_body)$" | line_format `{{ .event_name }} · {{ .body_length }} B{{ if .body_truncated }} (truncated){{ end }} · {{ .body }}`'') ];
      newestFirst = false;
      wrap = false;
      h = 14;
    })
    (d.table {
      title = "Traces";
      description = "Each prompt of the session as a trace: click one to see where the time went (model, tools, waiting for you).";
      targets = [{
        datasource = d.ds.tempo;
        queryType = "traceql";
        query = ''{.session.id=~"''${session:regex}.*" && .fleet.context=~"$context" && name="claude_code.interaction"}'';
        limit = 100;
        tableType = "traces";
      }];
      w = 24;
      h = 10;
    })
  ];
}
