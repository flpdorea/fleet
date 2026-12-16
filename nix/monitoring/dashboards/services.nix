# The fleet's services: whether each is up, what each context and the
# monitoring stack use of the machine, and the logs where they say what
# went wrong.
{ lib, d, contexts, ... }:

let
  rate = m: "rate(${m}[$__rate_interval])";
  # The units worth watching: each context's, the network and the stack.
  watched = ''name=~"(orca-serve|fleet-keyring|fleet-setup)-.*|tailscaled.service|sshd.service|(grafana|prometheus|loki|tempo|opentelemetry-collector|cadvisor|prometheus-.*-exporter).service"'';
  stackUnits = ''id=~"/system.slice/(grafana|prometheus|loki|tempo|opentelemetry-collector|cadvisor|prometheus-.*-exporter)\\.service"'';
  unitLabel = q: ''label_replace(${q}, "unit", "$1", "id", "/system.slice/(.*)\\.service")'';
  slice = c: ''id="/user.slice/user-${toString c.uid}.slice"'';
  perContext = f: lib.mapAttrsToList (ctx: c: d.prom (f c) ctx) contexts;
  activeMap = d.valueMappings { "1" = [ "Active" "green" ]; "0" = [ "Down" "red" ]; };
in
d.dashboard {
  uid = "fleet-services";
  time = "now-12h";
  title = "Services";
  description = "The fleet's units, what each context uses, the monitoring stack and the services' logs.";
  tags = [ "fleet" ];
  links = d.tagLinks "fleet";
  variables = [{
    type = "query";
    name = "service";
    label = "Logs of";
    datasource = d.ds.loki;
    query = { label = "service_name"; refId = "LokiVariableQueryEditor-VariableQuery"; stream = ""; type = 1; };
    definition = "label_values(service_name)";
    refresh = 2;
    sort = 1;
    multi = true;
    includeAll = true;
    allValue = ".+";
    current = { text = [ "All" ]; value = [ "$__all" ]; };
    options = [ ];
  }];
  panels = [
    (d.row "Units")
  ] ++ lib.mapAttrsToList (ctx: _: d.stat {
    title = "Orca ${ctx}";
    targets = [ (d.prom ''max(systemd_unit_state{name="orca-serve-${ctx}.service",state="active"}) or vector(0)'' "") ];
    mappings = activeMap;
    colorMode = "background";
    graph = false;
  }) contexts ++ lib.mapAttrsToList (ctx: _: d.stat {
    title = "Keyring ${ctx}";
    targets = [ (d.prom ''max(systemd_unit_state{name="fleet-keyring-${ctx}.service",state="active"}) or vector(0)'' "") ];
    mappings = activeMap;
    colorMode = "background";
    graph = false;
  }) contexts ++ [
    (d.stat {
      title = "Failed units";
      targets = [ (d.prom ''count(systemd_unit_state{state="failed"} == 1) or vector(0)'' "") ];
      thresholds = d.greenToRed 1 1;
      colorMode = "background";
      graph = false;
    })
    (d.stat {
      title = "Restarts 24h";
      description = "Automatic restarts of the watched units: a unit that keeps crashing shows here.";
      targets = [ (d.prom "sum(increase(systemd_service_restart_total{${watched}}[24h])) or vector(0)" "") ];
      thresholds = d.greenToRed 1 5;
      decimals = 0;
      graph = false;
    })
    (d.stateTimeline {
      title = "Unit states";
      # Short names (orca-serve-personal, not fleet-orca-serve-personal.service)
      # so the labels fit a phone.
      targets = [ (d.prom ''label_replace(max by (name) (systemd_unit_state{${watched},state="active"}), "name", "$1", "name", "(?:fleet-)?(.*?)(?:\\.service)?")'' "{{name}}") ];
      mappings = activeMap;
      h = 9;
    })
    (d.table {
      title = "Failed units";
      description = "Units systemd gave up on. As root: systemctl status <unit>.";
      targets = [ (d.promTable ''systemd_unit_state{state="failed"} == 1'') ];
      columns = [ (d.col "name" "Unit") (d.col "type" "Type") ];
      w = 8;
    })
    (d.timeseries {
      title = "Restarts";
      targets = [ (d.prom "sum by (name) (increase(systemd_service_restart_total{${watched}}[1h])) > 0" "{{name}}") ];
      draw = "bars";
      fill = 80;
      w = 16;
      decimals = 0;
      noValue = "None";
    })

    (d.row "Contexts")
    (d.timeseries {
      title = "CPU per context";
      description = "Cores used by each context: its Orca, its agents and everything they run.";
      targets = perContext (c: rate "container_cpu_usage_seconds_total{${slice c}}");
      unit = "short";
      w = 6;
    })
    (d.timeseries {
      title = "Memory per context";
      description = "Working set of each context. The kernel throttles a context at 42% of the RAM and kills inside it at 45% (the dashed line).";
      targets = perContext (c: "container_memory_working_set_bytes{${slice c}}")
        ++ [ (d.prom "node_memory_MemTotal_bytes * 0.45" "limit") ];
      unit = "bytes";
      w = 6;
      overrides = [ (d.override "limit" { "custom.lineStyle" = { fill = "dash"; dash = [ 10 10 ]; }; "custom.fillOpacity" = 0; color = { mode = "fixed"; fixedColor = "red"; }; }) ];
    })
    (d.timeseries {
      title = "Disk IO per context";
      description = "Bytes each context reads and writes: builds, installs, git and Docker images.";
      targets = perContext (c: "sum(${rate "container_fs_reads_bytes_total{${slice c}}"}) + sum(${rate "container_fs_writes_bytes_total{${slice c}}"})");
      unit = "Bps";
      w = 6;
    })
    (d.timeseries {
      title = "Memory pressure per context";
      description = "Share of time a context's tasks waited for memory. It rises when a context nears its 42% limit and the kernel starts throttling it.";
      targets = perContext (c: rate "container_pressure_memory_waiting_seconds_total{${slice c}}");
      unit = "percentunit";
      w = 6;
      fill = 0;
    })

    (d.row "Monitoring stack")
    (d.timeseries {
      title = "Stack CPU";
      targets = [ (d.prom (unitLabel (rate "container_cpu_usage_seconds_total{${stackUnits}}")) "{{unit}}") ];
      stack = true;
      fill = 40;
      w = 8;
    })
    (d.timeseries {
      title = "Stack memory";
      targets = [ (d.prom (unitLabel "container_memory_working_set_bytes{${stackUnits}}") "{{unit}}") ];
      unit = "bytes";
      stack = true;
      fill = 40;
      w = 8;
    })
    (d.timeseries {
      title = "Prometheus storage";
      targets = [
        (d.prom "prometheus_tsdb_storage_blocks_bytes" "blocks")
        (d.prom ''sum(prometheus_tsdb_wal_storage_size_bytes{job="prometheus"})'' "WAL")
        (d.prom "prometheus_tsdb_head_series" "series")
      ];
      unit = "bytes";
      w = 8;
      overrides = [ (d.override "series" { unit = "short"; "custom.axisPlacement" = "right"; }) ];
    })
    (d.timeseries {
      title = "Collector intake";
      description = "What the OpenTelemetry Collector accepted, per signal.";
      targets = [
        (d.prom "sum(${rate "otelcol_receiver_accepted_metric_points_total"})" "metric points")
        (d.prom "sum(${rate "otelcol_receiver_accepted_log_records_total"})" "log records")
        (d.prom "sum(${rate "otelcol_receiver_accepted_spans_total"})" "spans")
      ];
      unit = "ops";
      w = 12;
    })
    (d.timeseries {
      title = "Collector losses";
      description = "Data refused on intake or that failed to reach Prometheus, Loki or Tempo. Should stay at zero.";
      targets = lib.concatMap (signal: [
        (d.prom "sum by (exporter) (${rate "otelcol_exporter_send_failed_${signal}_total"}) > 0" "${signal} failed: {{exporter}}")
        (d.prom "sum by (receiver) (${rate "otelcol_receiver_refused_${signal}_total"}) > 0" "${signal} refused: {{receiver}}")
      ]) [ "metric_points" "log_records" "spans" ];
      noValue = "None";
      unit = "ops";
      w = 12;
      draw = "bars";
      fill = 80;
    })

    (d.row "Logs")
    (d.timeseries {
      title = "Log volume";
      targets = [ (d.loki ''sum by (service_name) (count_over_time({service_name=~"$service", service_name!="claude-code"} [$__auto]))'' // { legendFormat = "{{service_name}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    })
    (d.timeseries {
      title = "Errors and warnings over time";
      targets = [ (d.loki ''sum by (service_name) (count_over_time({service_name=~"$service", service_name!="claude-code"} | severity_text=~"error|warn" [$__auto]))'' // { legendFormat = "{{service_name}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      w = 12;
    })
    (d.logs {
      title = "Errors and warnings";
      targets = [ (d.loki ''{service_name=~"$service", service_name!="claude-code"} | severity_text=~"error|warn"'') ];
      h = 12;
    })
    (d.logs {
      title = "All logs";
      targets = [ (d.loki ''{service_name=~"$service", service_name!="claude-code"}'') ];
      h = 14;
    })
  ];
}
