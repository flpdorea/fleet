# How you work with the agents: when, how much of the time they run on
# their own, how many at once, and how you talk to them.
{ lib, d, c, ... }:

let
  prompts = c.events "user_prompt";
in
d.dashboard {
  uid = "claude-rhythm";
  time = "now-30d";
  refresh = "5m";
  title = "Claude Code · Work rhythm";
  description = "When you work with the agents, how long they run on their own, how many run at once, and how you prompt them.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.varsNoModel;
  panels = [
    (d.row "Time")
    ((d.timeseries {
      title = "Active time";
      description = "You: time typing in a session. Agents: time running tools and the model.";
      targets = [
        (d.prom (c.sumStep "" (c.active ''${c.sel}, type="user"'')) "you")
        (d.prom (c.sumStep "" (c.active ''${c.sel}, type="cli"'')) "agents")
      ];
      unit = "s";
      draw = "bars";
      stack = true;
      fill = 80;
      w = 16;
    }) // c.every "5m")
    ((d.timeseries {
      title = "Autonomy";
      description = "Agent time for every minute of yours. Higher means the agents get further between your messages.";
      targets = [ (d.prom ''${c.sumStep "" (c.active ''${c.sel}, type="cli"'')} / ${c.sumStep "" (c.active ''${c.sel}, type="user"'')}'' "agent minutes per minute of yours") ];
      decimals = 1;
      w = 8;
    }) // c.every "5m")
    ((d.timeseries {
      title = "Agents at once";
      description = "Sessions active in the same 5 minutes.";
      targets = [ (d.prom "count(count by (session_id) (${c.perStep (c.active ''${c.sel}, type="cli"'')} > 0)) or vector(0)" "sessions") ];
      decimals = 0;
      lineInterpolation = "stepAfter";
      w = 24;
    }) // c.every "1m")

    (d.row "Prompts")
    ((d.timeseries {
      title = "Prompts";
      description = "Your messages; mid-turn: sent while the agent was still working.";
      targets = [
        (d.loki ''sum(count_over_time(${prompts} | delivery_mode!="mid_turn" [$__auto]))'' // { legendFormat = "prompts"; })
        (d.loki ''sum(count_over_time(${prompts} | delivery_mode="mid_turn" [$__auto]))'' // { legendFormat = "mid-turn"; })
      ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 12;
    }) // c.every "5m")
    ((d.timeseries {
      title = "Prompt length";
      description = "Median characters per prompt. Short prompts on big tasks leave the agent guessing; long ones are often worth a skill.";
      targets = [ (d.loki "quantile_over_time(0.5, ${prompts} | unwrap prompt_length [$__auto]) by (service_name)" // { legendFormat = "median length"; }) ];
      w = 12;
    }) // c.every "5m")
    (d.bargauge {
      title = "Slash commands";
      targets = [ (d.lokiInstant ''sort_desc(sum by (command_name) (count_over_time(${prompts} | command_name!="" [$__range])))'' // { legendFormat = "/{{command_name}}"; }) ];
      rows = true;
      unit = "short";
      max = null;
      thresholds = d.oneColor "purple";
      w = 8;
      h = 9;
    })
    (d.bargauge {
      title = "Sessions per repository";
      targets = [ (d.promInstant ''sort_desc(label_replace(${c.sumTotal "vcs_repository_name" (c.sessions c.sel)}, "vcs_repository_name", "(no repository)", "vcs_repository_name", ""))'' "{{vcs_repository_name}}") ];
      unit = "short";
      max = null;
      thresholds = d.oneColor "blue";
      w = 8;
      h = 9;
    })
    (d.bargauge {
      title = "Mentions";
      description = "What you point the agent at with @: files, directories, agents, MCP resources.";
      targets = [ (d.lokiInstant "sort_desc(sum by (mention_type) (count_over_time(${c.events "at_mention"} [$__range])))" // { legendFormat = "{{mention_type}}"; }) ];
      rows = true;
      unit = "short";
      max = null;
      thresholds = d.oneColor "green";
      w = 8;
      h = 9;
    })
  ];
}
