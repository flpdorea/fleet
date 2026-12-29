# Grafana's alert rules, and the Discord channels they go to.
#
# Every rule carries a `channel` label, and the notification policy sends
# it to that channel's webhook:
#
#   critical  the machine or a context is down, or about to be
#   warnings  something is drifting and needs a look this week
#   cost      the plan's limits are close, or the pace will hit them
#   quality   Claude is failing: API errors, its status page
#
# A rule fires while its query returns a series: each query filters
# itself down to what is wrong, and returns a positive number then.
{ lib, contexts, panel }:

let
  # `link`: the panel that explains the alert (`panel <dashboard uid>
  # <title>`); the notification links to it. `range`: how many seconds
  # back query A may read (its own [..] window must fit in it).
  rule = { uid, title, channel, expr, link, for ? "5m", summary, description ? "", datasource ? "prometheus", range ? 600 }: {
    inherit uid title for;
    condition = "C";
    data = [
      {
        refId = "A";
        relativeTimeRange = { from = range; to = 0; };
        datasourceUid = datasource;
        model = { refId = "A"; inherit expr; instant = true; } // lib.optionalAttrs (datasource == "loki") { queryType = "instant"; };
      }
      {
        refId = "C";
        relativeTimeRange = { from = 0; to = 0; };
        datasourceUid = "__expr__";
        model = {
          refId = "C";
          type = "threshold";
          expression = "A";
          conditions = [{ evaluator = { type = "gt"; params = [ 0 ]; }; }];
        };
      }
    ];
    # Nothing returned means nothing is wrong; a query that fails (a store
    # restarting) keeps the last state rather than flapping.
    noDataState = "OK";
    execErrState = "KeepLast";
    labels = { inherit channel; };
    annotations = { inherit summary description; } // link;
    isPaused = false;
  };

  value = ''{{ printf "%.0f" $values.A.Value }}'';
  root = ''mountpoint="/"'';
  cores = ''scalar(count(node_cpu_seconds_total{mode="idle"}))'';
  claudeEvents = name: ''{service_name="claude-code"} | event_name="${name}"'';

  # The share of time each context's tasks waited for memory, one series per
  # context, named by `fleet_context`: the slice only carries the user's uid.
  memoryPressure = window: lib.concatStringsSep " or " (lib.mapAttrsToList (ctx: c:
    ''label_replace(rate(container_pressure_memory_waiting_seconds_total{id="/user.slice/user-${toString c.uid}.slice"}[${window}]), "fleet_context", "${ctx}", "", "")''
  ) contexts);

  # The share of a plan window gone, and where its use ends at this pace.
  win = m: w: ''max by (fleet_context) (${m}{provider="claude", window="${w}"})'';
  elapsed = w: "(1 - (${win "fleet_plan_resets_at_seconds" w} - time()) / (${win "fleet_plan_window_minutes" w} * 60))";
  # The floor keeps the first minutes of a window from dividing by almost
  # nothing; the rules below also wait until part of the window has passed.
  pace = w: "100 * ${win "fleet_plan_used_ratio" w} / clamp_min(${elapsed w}, 0.02)";

  groups = {
    machine = [
      (rule {
        uid = "fleet-disk-full";
        title = "Disk almost full";
        link = panel "fleet-machine" "Free on / and the 7-day forecast";
        channel = "critical";
        expr = "100 * (1 - node_filesystem_avail_bytes{${root}} / node_filesystem_size_bytes{${root}}) > 90";
        summary = "/ is ${value}% full";
        description = "Free space with `nix-collect-garbage -d` as root, or look for what grew on the Machine dashboard.";
      })
      (rule {
        uid = "fleet-memory";
        title = "Memory exhausted";
        link = panel "fleet-machine" "Memory";
        channel = "critical";
        expr = "100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) > 95";
        for = "10m";
        summary = "Memory ${value}% used";
        description = "The kernel is about to kill processes. The Services dashboard shows which context uses it.";
      })
      (rule {
        uid = "fleet-tailnet";
        title = "Tailnet down";
        link = panel "fleet-machine" "Tailnet";
        channel = "critical";
        expr = ''(1 - max(node_network_carrier{device="tailscale0"}) > 0) or absent(node_network_carrier{device="tailscale0"})'';
        summary = "tailscale0 has no carrier: the VPS is unreachable over SSH and Orca";
        description = "Check `tailscaled` from the provider's console.";
      })
      (rule {
        uid = "fleet-disk-week";
        title = "Disk full within a week";
        link = panel "fleet-machine" "Free on / and the 7-day forecast";
        channel = "warnings";
        expr = "node_filesystem_avail_bytes{${root}} / clamp_min(-deriv(node_filesystem_avail_bytes{${root}}[1d]), 1e-9) / 86400 < 7";
        for = "1h";
        summary = "At the last day's pace, / is full in ${value} days";
      })
      (rule {
        uid = "fleet-oom";
        title = "Out of memory kill";
        link = panel "fleet-machine" "Swap and OOM kills";
        channel = "warnings";
        expr = "increase(node_vmstat_oom_kill[10m]) > 0";
        for = "0s";
        summary = "The kernel killed ${value} process(es) for memory";
        description = "The journal says which: `journalctl -k | grep -i oom`.";
      })
      (rule {
        uid = "fleet-load";
        title = "Machine overloaded";
        link = panel "fleet-machine" "Load average";
        channel = "warnings";
        expr = "node_load15 / ${cores} > 2";
        for = "30m";
        summary = "Load is ${value} times the cores for 30 minutes";
      })
      (rule {
        uid = "fleet-clock";
        title = "Clock not synchronised";
        link = panel "fleet-machine" "Clock synced";
        channel = "warnings";
        expr = "1 - node_timex_sync_status > 0";
        for = "30m";
        summary = "The clock has not been synchronised for 30 minutes";
      })
    ];

    services = [
      (rule {
        uid = "fleet-unit-failed";
        title = "Unit failed";
        link = panel "fleet-services" "Unit states";
        channel = "critical";
        expr = ''systemd_unit_state{state="failed"} == 1'';
        summary = "{{ $labels.name }} failed";
        description = "`systemctl status {{ $labels.name }}` and `journalctl -u {{ $labels.name }}` as root.";
      })
      (rule {
        uid = "fleet-orca-down";
        title = "Orca down";
        link = panel "fleet-services" "Unit states";
        channel = "critical";
        expr = ''1 - systemd_unit_state{name=~"orca-serve-.*", state="active"} > 0'';
        summary = "{{ $labels.name }} is not running: the context's agents are unreachable";
        description = "`fleet logs orca` as the context's user, then `fleet restart orca`.";
      })
      (rule {
        uid = "fleet-context-memory";
        title = "Context short of memory";
        link = panel "fleet-services" "Memory pressure per context";
        channel = "warnings";
        # Pressure, not use: page cache alone can hold a context near its
        # limit for hours while nothing waits. Ordinary bursts reach 30%
        # for a moment; a context that is running out stays above it, and
        # minutes later hardly runs, so neither the window nor `for` can be
        # much longer.
        expr = "100 * (${memoryPressure "2m"}) > 30";
        for = "1m";
        summary = "{{ $labels.fleet_context }} is short of memory: its tasks spend ${value}% of the time waiting for it";
        description = "It can stop responding within minutes. To find what to stop, as root: `systemd-cgtop -m {{ $labels.id }}` (services and containers) and `ps -u {{ $labels.fleet_context }} -o pid,rss,comm --sort=-rss | head` (processes).";
      })
      (rule {
        uid = "fleet-unit-restarts";
        title = "Unit restarting";
        link = panel "fleet-services" "Restarts";
        channel = "warnings";
        expr = "increase(systemd_service_restart_total[30m]) > 2";
        for = "0s";
        summary = "{{ $labels.name }} restarted ${value} times in 30 minutes";
      })
      (rule {
        uid = "fleet-target-down";
        title = "Monitoring target down";
        link = panel "fleet-services" "Unit states";
        channel = "warnings";
        expr = ''1 - up{job!~"statuspage-.*"} > 0'';
        for = "10m";
        summary = "Prometheus cannot read {{ $labels.job }}: its dashboards are missing data";
      })
      (rule {
        uid = "fleet-plan-usage";
        title = "Plan usage not updating";
        link = panel "claude-overview" "Plan used over time";
        channel = "warnings";
        expr = "1 - fleet_plan_up > 0";
        for = "15m";
        summary = "Orca has not reported {{ $labels.fleet_context }}'s plan usage for 15 minutes";
        description = "`journalctl -u fleet-plan-usage-{{ $labels.fleet_context }}` as root.";
      })
      (rule {
        uid = "fleet-statuspage-down";
        title = "Status page unreachable";
        link = panel "fleet-status" "Read by Prometheus";
        channel = "warnings";
        expr = ''1 - up{job=~"statuspage-.*"} > 0'';
        for = "30m";
        summary = "Prometheus cannot read {{ $labels.statuspage }}'s status page";
      })
      (rule {
        uid = "fleet-github-incident";
        title = "GitHub incident";
        link = panel "fleet-status" "Open incidents";
        channel = "warnings";
        expr = ''count by (incident, impact, link) (statuspage_incident_info{statuspage="github", impact=~"major|critical"})'';
        for = "0s";
        summary = "GitHub: {{ $labels.incident }} ({{ $labels.impact }})";
        description = "{{ $labels.link }}";
      })
    ];

    plan = [
      (rule {
        uid = "claude-plan-high";
        title = "Plan window almost used";
        link = panel "claude-overview" "Plan used";
        channel = "cost";
        expr = "100 * fleet_plan_used_ratio >= 80";
        for = "0s";
        summary = "{{ $labels.fleet_context }}: the {{ $labels.window }} window is ${value}% used";
        description = "It resets at the time the Claude Code dashboard shows. A lighter model or effort stretches what is left.";
      })
      (rule {
        uid = "claude-week-pace";
        title = "Week heading over the limit";
        link = panel "claude-overview" "Week pace";
        channel = "cost";
        # Not before a day or so of the week: earlier, one busy hour
        # extrapolates to a week over the limit.
        expr = "${pace "weekly"} > 100 and ${elapsed "weekly"} > 0.15";
        for = "1h";
        summary = "{{ $labels.fleet_context }}: at this pace the week ends at ${value}% of the limit";
        description = "The Usage and Efficiency dashboards show where the tokens go.";
      })
      (rule {
        uid = "claude-session-pace";
        title = "Session heading over the limit";
        link = panel "claude-overview" "Session pace";
        channel = "cost";
        # Not in the window's first 90 minutes, for the same reason.
        expr = "${pace "session"} > 100 and ${elapsed "session"} > 0.3";
        for = "15m";
        summary = "{{ $labels.fleet_context }}: at this pace the 5-hour window ends at ${value}% of the limit";
      })
    ];

    claude = [
      (rule {
        uid = "claude-api-errors";
        title = "Claude API errors";
        link = panel "claude-api" "Errors by status";
        channel = "quality";
        datasource = "loki";
        range = 900;
        # A failed attempt logs api_error and no api_request: divide by both.
        # Spelled as `or`, not a regex: see dashboards/claude/api.nix.
        expr = ''(sum by (fleet_context) (count_over_time(${claudeEvents "api_error"} [15m])) / sum by (fleet_context) (count_over_time({service_name="claude-code"} | (event_name="api_request" or event_name="api_error") [15m])) > 0.1) and sum by (fleet_context) (count_over_time(${claudeEvents "api_error"} [15m])) >= 3'';
        for = "0s";
        summary = "{{ $labels.fleet_context }}: {{ humanizePercentage $values.A.Value }} of the API requests failed in 15 minutes";
        description = "The API dashboard shows the status codes; Claude's status page may explain them.";
      })
      (rule {
        uid = "claude-gave-up";
        title = "Claude gave up on requests";
        link = panel "claude-api" "Gave up";
        channel = "quality";
        datasource = "loki";
        range = 900;
        expr = ''sum by (fleet_context) (count_over_time(${claudeEvents "api_retries_exhausted"} [15m])) > 0'';
        for = "0s";
        summary = "{{ $labels.fleet_context }}: ${value} request(s) failed after every retry in 15 minutes";
      })
      (rule {
        uid = "claude-incident";
        title = "Claude incident";
        link = panel "claude-api" "Open incidents";
        channel = "quality";
        expr = ''count by (incident, impact, link) (statuspage_incident_info{statuspage="claude"})'';
        for = "0s";
        summary = "Claude: {{ $labels.incident }} ({{ $labels.impact }})";
        description = "{{ $labels.link }}";
      })
    ];
  };
in
{
  channels = [ "critical" "warnings" "cost" "quality" "summary" ];

  rules = {
    apiVersion = 1;
    groups = lib.mapAttrsToList (name: rules: {
      orgId = 1;
      inherit name rules;
      folder = "fleet";
      interval = "1m";
    }) groups;
  };

  # The Discord message: one line per alert, its description below.
  templates = {
    apiVersion = 1;
    templates = [{
      orgId = 1;
      name = "fleet";
      template = ''
        {{ define "fleet.title" }}{{ if eq .Status "firing" }}{{ .CommonLabels.alertname }}{{ else }}Resolved: {{ .CommonLabels.alertname }}{{ end }}{{ end }}
        {{ define "fleet.message" }}{{ range .Alerts }}{{ if eq .Status "firing" }}- {{ else }}- resolved: {{ end }}{{ .Annotations.summary }}
        {{ if and (eq .Status "firing") .Annotations.description }}  {{ .Annotations.description }}
        {{ end }}{{ if eq .Status "firing" }}  [Open panel]({{ .PanelURL }}) · [Silence]({{ .SilenceURL }})
        {{ end }}{{ end }}{{ end }}
      '';
    }];
  };
}
