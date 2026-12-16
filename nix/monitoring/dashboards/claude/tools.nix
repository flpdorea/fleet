# What the agents run, how it goes, and where they wait for you.
{ lib, d, c, ... }:

let
  results = c.events "tool_result";
  decisions = c.events "tool_decision";
  # TraceQL over the agents' spans; Tempo's local-blocks processor answers
  # the metric queries (rate, quantiles) for the last hours it keeps.
  traceql = query: { datasource = d.ds.tempo; queryType = "traceql"; inherit query; limit = 50; tableType = "traces"; };
  traceqlMetric = query: legend: { datasource = d.ds.tempo; queryType = "traceql"; inherit query; metricsQueryType = "range"; legendFormat = legend; };
  spanSel = ''resource.service.name="claude-code" && .fleet.context=~"$context"'';
  bashCmd = ''label_format cmd=`{{ regexReplaceAll "^.*\"bash_command\":\"([^\"]*)\".*$" .tool_parameters "$1" }}`'';
in
d.dashboard {
  uid = "claude-tools";
  refresh = "30s";
  title = "Claude Code · Tools and permissions";
  description = "Which tools the agents call, how often they fail and how long they take, and where they wait for your approval.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.varsContext;
  panels = [
    (d.row "Tools")
    (d.stat {
      title = "Tool calls";
      targets = [ (d.lokiInstant "sum(count_over_time(${results} [$__range]))") ];
      decimals = 0;
      graph = false;
    })
    (d.stat {
      title = "Failed";
      description = "Share of tool calls that returned an error.";
      targets = [ (d.lokiInstant ''sum(count_over_time(${results} | success="false" [$__range])) / sum(count_over_time(${results} [$__range]))'') ];
      unit = "percentunit";
      thresholds = d.greenToRed 0.05 0.15;
      graph = false;
    })
    (d.stat {
      title = "Rejected";
      description = "Tool calls refused: by you, by a hook, or by the permission rules.";
      targets = [ (d.lokiInstant ''sum(count_over_time(${decisions} | decision="reject" [$__range])) or vector(0)'') ];
      decimals = 0;
      graph = false;
    })
    (d.stat {
      title = "Asked you";
      description = "Tool calls that waited for your approval (the rest were allowed by the rules or a hook).";
      targets = [ (d.lokiInstant ''sum(count_over_time(${decisions} | source=~"user_.*" [$__range])) or vector(0)'') ];
      decimals = 0;
      graph = false;
    })
    (d.stat {
      title = "Waiting for you";
      description = "Time the agents spent blocked on a permission prompt (from the traces Tempo keeps).";
      targets = [ (traceqlMetric ''{${spanSel} && name="claude_code.tool.blocked_on_user"} | sum_over_time(duration)'' "") ];
      unit = "s";
      reduce = "sum";
      graph = false;
      w = 8;
    })
    ((d.timeseries {
      title = "Calls by tool";
      targets = [ (d.loki "sum by (tool_name) (count_over_time(${results} [$__auto]))" // { legendFormat = "{{tool_name}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Failures by tool";
      targets = [ (d.loki ''sum by (tool_name) (count_over_time(${results} | success="false" [$__auto]))'' // { legendFormat = "{{tool_name}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      noValue = "None";
      w = 12;
    }) // c.every "1m")
    (d.table {
      title = "Tools";
      description = "Calls, failures and duration per tool over the time range.";
      targets = [
        (d.lokiInstant "sum by (tool_name) (count_over_time(${results} [$__range]))")
        (d.lokiInstant ''sum by (tool_name) (count_over_time(${results} | success="false" [$__range]))'')
        (d.lokiInstant "quantile_over_time(0.5, ${results} | unwrap duration_ms [$__range]) by (tool_name)")
        (d.lokiInstant "quantile_over_time(0.95, ${results} | unwrap duration_ms [$__range]) by (tool_name)")
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            renameByName = { tool_name = "Tool"; "Value #A" = "Calls"; "Value #B" = "Failed"; "Value #C" = "Median"; "Value #D" = "p95"; };
          };
        }
      ];
      sortBy = [{ displayName = "Calls"; desc = true; }];
      overrides = [
        (d.override "/Median|p95/" { unit = "ms"; })
        (d.override "Failed" { "custom.cellOptions" = { type = "color-text"; }; thresholds = d.greenToRed 1 10; })
      ];
      w = 12;
      h = 10;
    })
    (d.table {
      title = "Most run shell commands";
      description = "The first word of each Bash command and how often it ran.";
      targets = [ (d.lokiInstant ''topk(25, sum by (cmd) (count_over_time(${results} | tool_name="Bash" | ${bashCmd} [$__range])))'') ];
      transformations = [ { id = "organize"; options = { excludeByName.Time = true; renameByName = { cmd = "Command"; "Value #A" = "Runs"; }; }; } ];
      sortBy = [{ displayName = "Runs"; desc = true; }];
      w = 12;
      h = 10;
    })

    (d.row "Permissions")
    ((d.timeseries {
      title = "Decisions";
      description = "Who decided each tool call: config (allow and deny rules), hook, or you (once, for the session, or by rejecting).";
      targets = [ (d.loki "sum by (decision, source) (count_over_time(${decisions} [$__auto]))" // { legendFormat = "{{decision}} · {{source}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Time blocked on you";
      description = "Median and slowest wait on a permission prompt (TraceQL metrics, recent hours).";
      targets = [
        (traceqlMetric ''{${spanSel} && name="claude_code.tool.blocked_on_user"} | quantile_over_time(duration, .5)'' "median")
        (traceqlMetric ''{${spanSel} && name="claude_code.tool.blocked_on_user"} | quantile_over_time(duration, .95)'' "p95")
      ];
      unit = "s";
      w = 12;
    }) // c.every "1m")
    (d.table {
      title = "Allowlist candidates";
      description = "Tool calls you approved by hand most often. Approving the same thing again and again is a permission rule waiting to be written (permissions.allow in settings).";
      targets = [ (d.lokiInstant ''topk(20, sum by (tool_name, tool_parameters) (count_over_time(${decisions} | decision="accept" | source=~"user_temporary|user_permanent" [$__range])))'') ];
      transformations = [ { id = "organize"; options = { excludeByName.Time = true; renameByName = { tool_name = "Tool"; tool_parameters = "Call"; "Value #A" = "Approvals"; }; }; } ];
      sortBy = [{ displayName = "Approvals"; desc = true; }];
      w = 12;
      h = 10;
    })
    (d.table {
      title = "Rejected calls";
      targets = [ (d.lokiInstant ''sum by (tool_name, source, tool_parameters, session_id) (count_over_time(${decisions} | decision="reject" [$__range]))'') ];
      transformations = [{
        id = "organize";
        options = {
          excludeByName.Time = true;
          indexByName = { tool_name = 0; source = 1; "Value #A" = 2; tool_parameters = 3; session_id = 4; };
          renameByName = { tool_name = "Tool"; source = "By"; "Value #A" = "Times"; tool_parameters = "Call"; session_id = "Session"; };
        };
      }];
      sortBy = [{ displayName = "Times"; desc = true; }];
      overrides = [ (d.override "Session" { links = [ c.sessionLink ]; }) ];
      w = 12;
      h = 10;
    })
    (d.bargauge {
      title = "Edits by language";
      description = "File edits (Edit, Write, NotebookEdit) accepted and rejected, by language.";
      targets = [ (d.promInstant ''sort_desc(${c.sumTotal "language, decision" (c.edits c.ctx)})'' "{{language}} · {{decision}}") ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "blue";
      w = 12;
      h = 10;
    })
    ((d.timeseries {
      title = "Permission mode changes";
      description = "Switches between modes (default, acceptEdits, plan, auto...), by what triggered them.";
      targets = [ (d.loki "sum by (to_mode) (count_over_time(${c.events "permission_mode_changed"} [$__auto]))" // { legendFormat = "to {{to_mode}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      noValue = "None";
      w = 12;
      h = 10;
    }) // c.every "1m")
    (d.table {
      title = "Slowest tool calls";
      description = "Traces of the slowest tool calls in the time range Tempo searches.";
      targets = [ (traceql ''{${spanSel} && name="claude_code.tool" && duration > 5s} | select(span.tool_name, span.full_command)'') ];
      w = 24;
      h = 10;
    })
  ];
}
