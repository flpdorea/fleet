# What each Orca bot used: API value, tokens, sessions, active time and the
# plugin's agent tasks, and the bots' share next to worktrees and folders.
#
# Claude Code's counters carry a session id and nothing about Orca. The
# orca-otel-exporter plugin's gauge orca_agent_session_info maps each session
# id to its workspace, and a session belongs to a bot when either
#
#   - the gauge carries orca_bot: the bot's name, which the plugin's polling
#     adds for sessions in a bot's home and for the workers a bot starts
#     (absent while the polling is off), or
#   - it ran in a bot's home: orca_workspace_kind="bot", where orca_workspace
#     is the home's folder.
#
# Both become one `bot` label. orca_bot wins, and each session keeps exactly
# one bot, so nothing counts twice when a session has series of both kinds.
# orca_bot is the name Orca shows (Scout) and a home's folder is not
# (scout): a session known by its home only takes the orca_bot of the tagged
# sessions of that home, so a bot does not show as two, and keeps the
# folder's name only when the time range has none.
# Bots are told apart by name: with several contexts selected, bots of the
# same name add up.
{ lib, d, c, ... }:

let
  # The plugin runs on its defaults, so its data names the context's Linux
  # user (user_name), which is the context's name, and not fleet_context
  # (docs/operations.md, Orca plugin).
  orcaCtx = ''user_name=~"$context"'';

  # The gauge only has the sessions heard from in the last day, so every
  # panel reads it over the whole time range, as seen at the range's end.
  seen = m: "max_over_time(${m}[$__range] @ end())";
  info = f: seen "orca_agent_session_info{${orcaCtx}${lib.optionalString (f != "") ", ${f}"}}";
  named = label: q: ''max by (session_id, bot) (label_replace(${q}, "bot", "$1", "${label}", "(.+)"))'';

  # The tagged sessions in bots' homes: they tell which orca_bot a home's
  # folder (orca_workspace) and project (orca_project) belong to.
  homeTag = bots: info ''orca_workspace_kind="bot", orca_bot!="", orca_bot=~"${bots}"'';
  nameBy = label: bots: "topk by (user_name, ${label}) (1, max by (user_name, ${label}, orca_bot) (${homeTag bots}))";
  untaggedHome = f: info ''orca_bot="", orca_workspace_kind="bot"${f}'';

  # One series per session of the bots that match `bots`, labelled `bot`:
  # tagged sessions by their orca_bot; then sessions known by their home
  # only, by the orca_bot of that home, or by its folder when no session
  # there is tagged. A session with a tagged series never counts by its
  # home, whatever `bots` selects, so it belongs to the same bot under every
  # filter. topk keeps one bot for a session that somehow has two.
  botOf = bots: lib.concatStrings [
    "topk by (session_id) (1, "
    (named "orca_bot" (info ''orca_bot!="", orca_bot=~"${bots}"''))
    " or on (session_id) (("
    (named "orca_bot" "max by (session_id, user_name, orca_workspace) (${untaggedHome ""}) * on (user_name, orca_workspace) group_left (orca_bot) ${nameBy "orca_workspace" bots}")
    " or on (session_id) "
    (named "orca_workspace" "${untaggedHome '', orca_workspace=~"${bots}"''} unless on (user_name, orca_workspace) ${homeTag ".+"}")
    ") unless on (session_id) ${info ''orca_bot!=""''}))"
  ];
  selected = botOf "$bot";
  every = botOf ".+";

  # A Claude Code counter, limited to the bots' sessions and labelled `bot`.
  ofBots = q: "${q} * on (session_id) group_left (bot) ${selected}";
  agg = by: q: "sum${lib.optionalString (by != "") " by (${by})"} (${q})";
  botTotal = by: m: agg by (ofBots (c.total m));
  botStep = by: m: agg by (ofBots (c.perStep m));

  # Where each session ran: bots (as above), or its workspace's kind.
  place = lib.concatStrings [
    "topk by (session_id) (1, "
    ''max by (session_id, place) (label_replace(${every}, "place", "bots", "", ""))''
    " or on (session_id) "
    ''max by (session_id, place) (label_replace(${info ''orca_workspace_kind!="bot"''}, "place", "''${1}s", "orca_workspace_kind", "(.+)"))''
    ")"
  ];
  # Every session's value by place; last the sessions with no place, which
  # the plugin never saw.
  byPlace = sumOf: lib.concatStrings [
    "sum by (place) (${sumOf (c.cost c.ctx)} * on (session_id) group_left (place) ${place})"
    " or "
    ''label_replace(sum (${sumOf (c.cost c.ctx)} unless on (session_id) ${place}), "place", "no workspace", "", "")''
  ];

  # The plugin's task metrics have no workspace. A task belongs to a bot by
  # orca_bot, which the plugin's polling adds to the task counter (not to
  # the durations); without it by its project, which for a bot's home is the
  # bot's own. A bot named like a project that also has worktrees or folders
  # is left out there: its tasks and the project's are one series. As for
  # sessions, a home's project takes the orca_bot of that home's tagged
  # sessions, and keeps its own name when there is none.
  workspaces = f: seen ''orca_workspace_count{${orcaCtx}, ${f}}'';
  botProjects = lib.concatStrings [
    "group by (user_name, orca_project) (${workspaces ''orca_workspace_kind="bot"''})"
    " unless on (user_name, orca_project) "
    "group by (user_name, orca_project) (${workspaces ''orca_workspace_kind!="bot"''} > 0)"
  ];
  tasksOfBots = range: metric:
    let
      untagged = f: "(${grown range ''${metric}{${orcaCtx}, orca_bot=""${f}}''}) * on (user_name, orca_project) group_left () (${botProjects})";
    in
    lib.concatStrings [
      ''label_replace(${grown range ''${metric}{${orcaCtx}, orca_bot!="", orca_bot=~"$bot"}''}, "bot", "$1", "orca_bot", "(.+)")''
      # `home` keeps these series apart from the tagged ones of the same
      # project, bot and outcome, which `or` would otherwise drop them for.
      " or "
      ''label_replace(label_replace(${untagged ""} * on (user_name, orca_project) group_left (orca_bot) ${nameBy "orca_project" "$bot"}, "bot", "$1", "orca_bot", "(.+)"), "home", "untagged", "", "")''
      " or "
      ''label_replace(${untagged '', orca_project=~"$bot"''} unless on (user_name, orca_project) ${homeTag ".+"}, "bot", "$1", "orca_project", "(.+)")''
    ];
  # A task series is first exported with its first task, long after the zero
  # Prometheus records at the plugin's start. When the range starts between
  # the two, `increase` has no sample to start from and misses that task:
  # add the series' lowest value in the range, the count it appeared with.
  grown = range: m: "(increase(${m}[${range}] anchored) + (min_over_time(${m}[${range}]) unless ${m} offset ${range})) or increase(${m}[${range}] anchored)";
  whole = "$__range";
  step = "$__interval";
  tasks = "orca_agent_tasks_total";
  # No task in the range gives NaN, which `>= 0` drops.
  taskQuantile = q: "histogram_quantile(${q}, ${agg "le, bot" (tasksOfBots whole "orca_agent_task_duration_seconds_bucket")}) >= 0";

  limits = "A session counts for a bot when it ran in the bot's home, or when the orca-otel-exporter plugin tags it with the bot. Workers a bot starts run in their own worktree: they count for the bot only once the plugin's polling is on, and as worktrees until then. Sessions from before the plugin ran have no workspace and count for no bot. A bot the plugin has not tagged in the time range shows under its home folder's name.";
  taskLimits = "Tasks are what the orca-otel-exporter plugin counts: one from the moment an agent starts working until it is done. Until the plugin's polling tags them with their bot, a bot's tasks are the ones of its home, found by its name: workers it starts are not counted, and a bot named like a project that has worktrees or folders shows no tasks.";

  bars = { draw = "bars"; stack = true; fill = 80; };
  # Grafana leaves out the name of a bar that is alone in its panel, unless
  # the field carries a display name of its own.
  named1 = name: panel: lib.recursiveUpdate panel { fieldConfig.defaults.displayName = name; };
in
d.dashboard {
  uid = "orca-bots";
  time = "now-7d";
  refresh = "1m";
  title = "Bots";
  description = "What each Orca bot used: API value, tokens, sessions, active time and agent tasks, and the bots' share next to worktrees and folders.";
  tags = [ "claude" "orca" ];
  links = c.links;
  variables = c.varsContext ++ [
    ((d.queryVar {
      name = "bot";
      label = "Bot";
      query = "query_result(count by (bot) (${every}))";
      regex = ''/bot="([^"]+)"/'';
    }) // { query = { query = "query_result(count by (bot) (${every}))"; refId = "var-bot"; qryType = 3; }; })
  ];
  panels = [
    (d.row "The bots over the time range")
    (d.stat {
      title = "API value";
      description = "${c.valueNote} ${limits}";
      targets = [ (d.promInstant (c.orZero (botTotal "" (c.cost c.ctx))) "") ];
      unit = "currencyUSD";
      decimals = 2;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Share of all value";
      description = "The selected bots' part of the value of every session of the context, in Orca or not. ${limits}";
      targets = [ (d.promInstant "(${c.orZero (botTotal "" (c.cost c.ctx))}) / ${c.sumTotal "" (c.cost c.ctx)}" "") ];
      unit = "percentunit";
      decimals = 1;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Tokens";
      description = "Input, output and cache tokens, every model. ${limits}";
      targets = [ (d.promInstant (c.orZero (botTotal "" (c.tokens c.ctx))) "") ];
      unit = "short";
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Sessions";
      description = "Sessions started, new and resumed. ${limits}";
      targets = [ (d.promInstant (c.orZero (botTotal "" (c.sessions c.ctx))) "") ];
      decimals = 0;
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Active time";
      description = "Yours typing in the bots' sessions, and the agents' running tools and the model. ${limits}";
      targets = [
        (d.promInstant (c.orZero (botTotal "" (c.active ''${c.ctx}, type="user"''))) "you")
        (d.promInstant (c.orZero (botTotal "" (c.active ''${c.ctx}, type="cli"''))) "agents")
      ];
      unit = "s";
      decimals = 0;
      graph = false;
      textMode = "value_and_name";
      w = 4;
    })
    (d.stat {
      title = "Agent tasks";
      description = taskLimits;
      targets = [ (d.promInstant (c.orZero (agg "" (tasksOfBots whole tasks))) "") ];
      decimals = 0;
      graph = false;
      w = 4;
    })

    (d.row "By bot")
    (d.table {
      title = "Bots";
      description = "Each bot's use over the time range. Active time is the agents'. Bots are told apart by name: with several contexts selected, bots of the same name add up. ${limits}";
      targets = [
        (d.promTable (botTotal "bot" (c.cost c.ctx)))
        (d.promTable (botTotal "bot" (c.tokens c.ctx)))
        (d.promTable (botTotal "bot" (c.tokens ''${c.ctx}, type="input"'')))
        (d.promTable (botTotal "bot" (c.tokens ''${c.ctx}, type="output"'')))
        (d.promTable (botTotal "bot" (c.tokens ''${c.ctx}, type="cacheRead"'')))
        (d.promTable (botTotal "bot" (c.tokens ''${c.ctx}, type="cacheCreation"'')))
        (d.promTable (botTotal "bot" (c.sessions c.ctx)))
        (d.promTable (botTotal "bot" (c.active ''${c.ctx}, type="cli"'')))
      ];
      columns = [
        (d.col "bot" "Bot")
        (d.col "Value #A" "API value")
        (d.col "Value #B" "Tokens")
        (d.col "Value #C" "Input")
        (d.col "Value #D" "Output")
        (d.col "Value #E" "Cache reads")
        (d.col "Value #F" "Cache writes")
        (d.col "Value #G" "Sessions")
        (d.col "Value #H" "Active time")
      ];
      sortBy = [{ displayName = "API value"; desc = true; }];
      overrides = [
        (d.override "API value" { unit = "currencyUSD"; decimals = 2; })
        (d.override "Sessions" { decimals = 0; })
        (d.override "Active time" { unit = "s"; decimals = 0; })
        (d.override "Tokens" { "custom.cellOptions" = { type = "gauge"; mode = "basic"; valueDisplayMode = "text"; }; color = { mode = "continuous-BlYlRd"; }; })
        # A bot with nothing of a kind has an empty cell: 0, not the empty
        # table's "None". The width keeps every figure whole on a phone,
        # where the table scrolls sideways.
        (d.override "/^(?!Bot$).*/" { noValue = "0"; "custom.minWidth" = 95; })
      ];
      w = 24;
      h = 8;
    })
    ((d.timeseries ({
      title = "API value by bot";
      description = "${c.valueNote} ${limits}";
      targets = [ (d.prom (botStep "bot" (c.cost c.ctx)) "{{bot}}") ];
      unit = "currencyUSD";
      w = 12;
    } // bars)) // c.every "1m")
    ((d.timeseries ({
      title = "Tokens by bot";
      description = limits;
      targets = [ (d.prom (botStep "bot" (c.tokens c.ctx)) "{{bot}}") ];
      w = 12;
    } // bars)) // c.every "1m")
    ((d.timeseries ({
      title = "Tokens by type";
      description = "The selected bots' tokens. cacheRead is input read from the prompt cache, cacheCreation input written to it. ${limits}";
      targets = [ (d.prom (botStep "type" (c.tokens c.ctx)) "{{type}}") ];
      w = 12;
    } // bars)) // c.every "1m")
    ((d.timeseries ({
      title = "Agents' active time by bot";
      description = "Time the agents spent running tools and the model. ${limits}";
      targets = [ (d.prom (botStep "bot" (c.active ''${c.ctx}, type="cli"'')) "{{bot}}") ];
      unit = "s";
      w = 12;
    } // bars)) // c.every "1m")

    (d.row "Bots, worktrees and folders")
    (d.pie {
      title = "Value by where the session ran";
      description = "Every session of the context, whatever the Bot filter says. bots: as counted above; worktrees and folders: the other Orca workspaces; no workspace: sessions the plugin never saw, from before it ran or started outside Orca. ${limits}";
      targets = [ (d.promInstant (byPlace c.total) "{{place}}") ];
      unit = "currencyUSD";
      w = 10;
      h = 9;
    })
    ((d.timeseries ({
      title = "Value by where the session ran, over time";
      description = "Every session of the context, whatever the Bot filter says. ${limits}";
      targets = [ (d.prom (byPlace c.perStep) "{{place}}") ];
      unit = "currencyUSD";
      w = 14;
      h = 9;
    } // bars)) // c.every "1m")

    (d.row "Agent tasks")
    (named1 "\${__field.labels.bot} · \${__field.labels.orca_agent_outcome}" (d.bargauge {
      title = "Tasks by bot and outcome";
      description = "${taskLimits} Orca sets an outcome for few tasks: most are unknown, and abandoned ones are agents whose terminal or workspace closed mid-task.";
      targets = [ (d.promInstant "sort_desc(${agg "bot, orca_agent_outcome" (tasksOfBots whole tasks)} > 0)" "{{bot}} · {{orca_agent_outcome}}") ];
      unit = "short";
      decimals = 0;
      max = null;
      thresholds = d.oneColor "blue";
      w = 8;
    }))
    ((d.timeseries ({
      title = "Tasks finished";
      description = taskLimits;
      targets = [ (d.prom (agg "orca_agent_outcome" (tasksOfBots step tasks)) "{{orca_agent_outcome}}") ];
      decimals = 0;
      w = 8;
    } // bars)) // c.every "1m")
    (d.bargauge {
      title = "Task duration";
      description = "How long each bot's tasks ran until the agent's turn ended: the median, and the time 9 tasks in 10 stay under. The plugin measures in buckets, so these are estimates, and only of the tasks in the bot's home: the plugin does not say which bot a duration belongs to, so a bot's workers are never counted here, and a bot named like a project that has worktrees or folders shows none.";
      # One sorted query, so the bars keep their order from one load to the
      # next: the medians, longest first, then the 90% marks.
      targets = [ (d.promInstant ''sort_desc(label_replace(${taskQuantile "0.5"}, "of", "median", "", "")) or sort_desc(label_replace(${taskQuantile "0.9"}, "of", "90%", "", ""))'' "{{bot}} · {{of}}") ];
      unit = "s";
      max = null;
      thresholds = d.oneColor "purple";
      w = 8;
    })

    (d.row "Sessions")
    (d.table {
      title = "The bots' sessions";
      description = "The selected bots' sessions that used the most over the time range. Click one to read it. ${limits}";
      targets = [
        (d.promTable "topk(25, ${botTotal "session_id, bot, fleet_context" (c.cost c.ctx)})")
        (d.promTable (botTotal "session_id, bot, fleet_context" (c.tokens c.ctx)))
        (d.promTable (botTotal "session_id, bot, fleet_context" (c.active ''${c.ctx}, type="cli"'')))
      ];
      transformations = [
        { id = "merge"; options = { }; }
        { id = "filterByValue"; options = { type = "include"; match = "any"; filters = [{ fieldName = "Value #A"; config = { id = "greater"; options.value = 0; }; }]; }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            indexByName = { session_id = 0; bot = 1; fleet_context = 2; "Value #A" = 3; "Value #B" = 4; "Value #C" = 5; };
            renameByName = { session_id = "Session"; bot = "Bot"; fleet_context = "Context"; "Value #A" = "API value"; "Value #B" = "Tokens"; "Value #C" = "Active time"; };
          };
        }
      ];
      sortBy = [{ displayName = "API value"; desc = true; }];
      overrides = [
        # Wide enough for every figure, and a fixed width that fits a whole
        # session id: on a phone the table scrolls sideways.
        (d.override "/.*/" { "custom.minWidth" = 95; })
        (d.override "API value" { unit = "currencyUSD"; decimals = 2; })
        (d.override "Active time" { unit = "s"; decimals = 0; })
        (d.override "Session" { links = [ c.sessionLink ]; "custom.width" = 335; })
        (d.override "Tokens" { "custom.cellOptions" = { type = "gauge"; mode = "basic"; valueDisplayMode = "text"; }; color = { mode = "continuous-BlYlRd"; }; })
      ];
      w = 24;
      h = 10;
    })
  ];
}
