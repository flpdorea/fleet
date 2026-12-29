# Monitoring: the machine's health, the fleet services, and (through OTLP)
# what the agents do. Every signal goes through one OpenTelemetry Collector
# and lands in a store Grafana reads:
#
#   node_exporter, systemd_exporter, cAdvisor --scrape--> Prometheus (metrics)
#   OTLP (agents), journald, /var/log/fleet --> Collector --> Prometheus (OTLP)
#                                                         --> Loki (logs)
#                                                         --> Tempo (traces)
#
# Metrics reach Prometheus over OTLP rather than remote write, because OTLP
# carries each counter's start time: Prometheus then records a zero there
# (created-timestamp-zero-ingestion), and an agent session's tokens count
# in full even when the session is shorter than one export interval. The
# dashboards sum counters with `increase(...[range] anchored)`, which does
# not extrapolate past the samples.
#
# Everything listens on 127.0.0.1 except Grafana, which the firewall leaves
# reachable through the tailnet only (tailscale0 is the one trusted
# interface; the internet sees SSH only).
{ agentsFor }:
{ config, lib, pkgs, ... }:

let
  cfg = config.fleet.monitoring;
  agents = agentsFor pkgs;
  allContexts = import ../homes/contexts.nix;
  contexts = lib.getAttrs config.fleet.contexts allContexts;

  ports = {
    otlpGrpc = 4317;
    otlpHttp = 4318;
    collectorMetrics = 8888;
    prometheus = 9090;
    loki = 3100;
    lokiGrpc = 9095;
    tempo = 3200;
    tempoGrpc = 9097;
    tempoOtlp = 4417;
    node = 9100;
    systemd = 9558;
    cadvisor = 9338;
    json = 7979;
  };
  local = port: "127.0.0.1:${toString port}";

  # Status pages (Atlassian Statuspage's summary.json), read by
  # json_exporter. Every field becomes a label on an info metric worth 1:
  # this json_exporter cannot map strings to numbers, so the recording
  # rules below turn the statuses into severities.
  statusPageExporter = pkgs.writeText "json-exporter.yml" (builtins.toJSON {
    modules.statuspage.metrics = [
      { name = "statuspage_status"; type = "object"; path = "{.status}";
        labels = { indicator = "{.indicator}"; description = "{.description}"; }; values.info = 1; }
      { name = "statuspage_component"; type = "object"; path = "{.components[*]}";
        labels = { component = "{.name}"; status = "{.status}"; is_group = "{.group}"; group_id = "{.group_id}"; }; values.info = 1; }
      { name = "statuspage_incident"; type = "object"; path = "{.incidents[*]}";
        labels = { incident = "{.name}"; impact = "{.impact}"; state = "{.status}"; link = "{.shortlink}"; }; values.info = 1; }
      { name = "statuspage_maintenance"; type = "object"; path = "{.scheduled_maintenances[*]}";
        labels = { maintenance = "{.name}"; state = "{.status}"; link = "{.shortlink}"; }; values.info = 1; }
    ];
  });

  # One severity per series, from the label holding a status's name.
  severity = metric: label: by: levels: "max by (${by}) (" + lib.concatStringsSep " or " (lib.mapAttrsToList
    (name: level: ''${metric}{${label}="${name}"} * ${toString level}'') levels) + ")";
  statusPageRules = builtins.toJSON {
    groups = [{
      name = "statuspage";
      rules = [
        { record = "statuspage:status:severity";
          expr = severity "statuspage_status_info" "indicator" "statuspage" { none = 0; minor = 1; major = 2; critical = 3; }; }
        { record = "statuspage:component:severity";
          expr = severity "statuspage_component_info" "status" "statuspage, component, is_group, group_id"
            { operational = 0; under_maintenance = 1; degraded_performance = 2; partial_outage = 3; major_outage = 4; }; }
        # A scheduled maintenance is listed as an incident too, with impact
        # "maintenance": it is planned, so it weighs nothing.
        { record = "statuspage:incident:impact";
          expr = severity "statuspage_incident_info" "impact" "statuspage, incident, state, link"
            { none = 0; maintenance = 0; minor = 1; major = 2; critical = 3; }; }
      ];
    }];
  };

  dashboards = import ./monitoring/dashboards { inherit lib pkgs contexts; };

  otlpEndpoint = "http://${local ports.otlpHttp}";

  # Claude Code's OpenTelemetry settings, which fleet-setup-<ctx> merges into
  # the env block of ~/.claude/settings.json (adding fleet.context to the
  # resource attributes), or removes when monitoring is off. Everything is
  # exported, content included: prompts, responses, tool input and output,
  # and the raw API bodies. They stay on this machine, in Loki and Tempo.
  claudeTelemetry = pkgs.writeText "fleet-claude-telemetry.json" (builtins.toJSON {
    enable = config.fleet.enable && cfg.enable;
    env = {
      CLAUDE_CODE_ENABLE_TELEMETRY = "1";
      # Traces: a span per prompt, model request and tool call (beta).
      CLAUDE_CODE_ENHANCED_TELEMETRY_BETA = "1";
      OTEL_METRICS_EXPORTER = "otlp";
      OTEL_LOGS_EXPORTER = "otlp";
      OTEL_TRACES_EXPORTER = "otlp";
      OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
      OTEL_EXPORTER_OTLP_ENDPOINT = otlpEndpoint;
      # Totals, which survive a collector restart; Prometheus wants them.
      OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE = "cumulative";
      OTEL_METRIC_EXPORT_INTERVAL = "15000";
      OTEL_LOG_USER_PROMPTS = "1";
      OTEL_LOG_ASSISTANT_RESPONSES = "1";
      OTEL_LOG_TOOL_DETAILS = "1";
      OTEL_LOG_TOOL_CONTENT = "1";
      OTEL_LOG_RAW_API_BODIES = "1";
      # Labels on every metric: the Claude Code version, how it was started
      # (cli, sdk-cli...), the repository and the host.
      OTEL_METRICS_INCLUDE_VERSION = "true";
      OTEL_METRICS_INCLUDE_ENTRYPOINT = "true";
      OTEL_METRICS_INCLUDE_REPOSITORY = "true";
      OTEL_RESOURCE_INCLUDE_HOST = "true";
    };
  });

  planUsage = pkgs.writeShellApplication {
    name = "fleet-plan-usage";
    runtimeInputs = (with pkgs; [ coreutils jq curl ]) ++ [ agents.orca ];
    text = builtins.readFile ./plan-usage.sh;
  };

  githubStats = pkgs.writeShellApplication {
    name = "fleet-github-stats";
    runtimeInputs = with pkgs; [ coreutils jq curl gh ];
    text = builtins.readFile ./github-stats.sh;
  };

  alerts = import ./monitoring/alerts.nix { inherit lib contexts; inherit (dashboards) panel; };
  # Each Discord channel's webhook URL, one file each, written by
  # `fleet alerts`: kept out of the store and out of fleet.nix.
  discordDir = "/var/lib/fleet/discord";
  alertingDir = "/run/fleet-grafana-alerting";

  # Grafana's contact points and notification policy, written when Grafana
  # starts for the channels that have a webhook then: one without sends its
  # alerts to the first channel set, and with none Grafana only shows them.
  grafanaAlerting = pkgs.writeShellApplication {
    name = "fleet-grafana-alerting";
    runtimeInputs = with pkgs; [ coreutils jq ];
    text = ''
      set=()
      for ch in ${lib.concatStringsSep " " (lib.remove "summary" alerts.channels)}; do
        [ -s "${discordDir}/$ch" ] && set+=("$ch")
      done
      channels=$(printf '%s\n' "''${set[@]}" | jq -R . | jq -sc 'map(select(. != ""))')
      all='${builtins.toJSON (lib.remove "summary" alerts.channels)}'
      install -d -m 0750 -g grafana ${alertingDir}
      # A channel whose file was removed is deleted from Grafana too.
      jq -n --argjson chs "$channels" --argjson all "$all" '{apiVersion: 1,
        deleteContactPoints: [($all - $chs)[] | {orgId: 1, uid: "discord-\(.)"}],
        contactPoints: [$chs[] | {
        orgId: 1, name: "discord-\(.)",
        receivers: [{uid: "discord-\(.)", type: "discord", disableResolveMessage: false, settings: {
          url: "$__file{${discordDir}/\(.)}",
          title: "{{ template \"fleet.title\" . }}",
          message: "{{ template \"fleet.message\" . }}",
          use_discord_username: false}}]}]}' > ${alertingDir}/contact-points.yaml
      jq -n --argjson chs "$channels" '{apiVersion: 1, policies: (if $chs == [] then [] else [{
        orgId: 1, receiver: "discord-\($chs[0])",
        group_by: ["alertname", "grafana_folder"],
        group_wait: "30s", group_interval: "5m", repeat_interval: "4h",
        routes: [$chs[] | {receiver: "discord-\(.)", object_matchers: [["channel", "=", .]]}]}] end)}' > ${alertingDir}/policies.yaml
      chgrp grafana ${alertingDir}/*.yaml
      chmod 0640 ${alertingDir}/*.yaml
      echo "alert channels: ''${set[*]:-none}"
    '';
  };

  dailySummary = pkgs.writeShellApplication {
    name = "fleet-daily-summary";
    runtimeInputs = with pkgs; [ coreutils gawk gnused jq curl tailscale ];
    text = builtins.readFile ./daily-summary.sh;
  };

  # Grafana's admin password and the key it encrypts its secrets with,
  # created once on the machine (never in the Nix store).
  grafanaSecrets = "/var/lib/fleet/grafana";
in
{
  options.fleet.monitoring = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Collect the machine's metrics, the services' logs and the agents'
        OpenTelemetry data, and show them in Grafana on the tailnet.
      '';
    };

    grafanaPort = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = ''
        Port Grafana listens on, reachable through the tailnet only. The
        test in tailscale/policy.hujson checks port 3000: change it too.
      '';
    };

    metricsRetention = lib.mkOption {
      type = lib.types.str;
      default = "90d";
      description = "How long Prometheus keeps metrics.";
    };

    logsRetention = lib.mkOption {
      type = lib.types.str;
      default = "720h";
      description = "How long Loki keeps logs and Tempo keeps traces (a Go duration).";
    };

    summaryAt = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 09:00:00";
      example = "*-*-* 09:00:00 America/Sao_Paulo";
      description = ''
        When to post the daily summary to the summary channel (set with
        `fleet alerts`): a systemd calendar expression, in the machine's time
        zone unless it names one.
      '';
    };

    statusPages = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {
        claude = "https://status.claude.com";
        github = "https://www.githubstatus.com";
      };
      example = { cloudflare = "https://www.cloudflarestatus.com"; };
      description = ''
        Status pages to follow, by name: the address of any page run on
        Atlassian Statuspage (it serves /api/v2/summary.json). Prometheus
        reads each one every minute.
      '';
    };
  };

  # Every context gets the telemetry file, so that turning monitoring off
  # takes the settings back out on the next setup.
  config = lib.mkMerge [
  (lib.mkIf config.fleet.enable {
    systemd.services = lib.mapAttrs' (ctx: _: lib.nameValuePair "fleet-setup-${ctx}" {
      environment.FLEET_CLAUDE_TELEMETRY = "${claudeTelemetry}";
      restartTriggers = [ claudeTelemetry ];
    }) contexts;
  })

  (lib.mkIf (config.fleet.enable && cfg.enable) {
    # --- Exporters ---------------------------------------------------------

    services.prometheus.exporters.node = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = ports.node;
      # Units are systemd_exporter's; cgroups cAdvisor's.
      enabledCollectors = [ "processes" ];
    };

    services.prometheus.exporters.systemd = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = ports.systemd;
      extraFlags = [ "--systemd.collector.enable-restart-count" ];
    };

    # CPU, memory and IO per cgroup: each context's user slice and each
    # service. Containers are not its business here, Docker is rootless.
    services.cadvisor = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = ports.cadvisor;
      extraOptions = [
        "--docker_only=false"
        "--housekeeping_interval=15s"
        "--store_container_labels=false"
        "--disable_metrics=advtcp,cpu_topology,cpuset,hugetlb,memory_numa,percpu,referenced_memory,resctrl,sched,tcp,udp,process"
      ];
    };

    services.prometheus.exporters.json = {
      enable = cfg.statusPages != { };
      listenAddress = "127.0.0.1";
      port = ports.json;
      configFile = statusPageExporter;
    };

    # --- Collector ---------------------------------------------------------

    services.opentelemetry-collector = {
      enable = true;
      package = pkgs.opentelemetry-collector-contrib;
      settings = {
        extensions.file_storage = {
          directory = "/var/lib/opentelemetry-collector/storage";
          create_directory = true;
        };

        receivers = {
          otlp.protocols = {
            grpc.endpoint = local ports.otlpGrpc;
            http.endpoint = local ports.otlpHttp;
          };
          journald = {
            directory = "/var/log/journal";
            priority = "info";
            storage = "file_storage";
          };
          # The fleet services log to files (fleet logs reads them there).
          # From the beginning: the first start ships what the files already
          # hold; after that, file_storage keeps each file's offset.
          filelog = {
            include = [ "/var/log/fleet/*.log" ];
            start_at = "beginning";
            include_file_name = true;
            storage = "file_storage";
          };
        };

        processors = {
          memory_limiter = {
            check_interval = "1s";
            limit_mib = 1024;
            spike_limit_mib = 256;
          };
          batch = { };
          # Claude Code is set to send totals (claudeTelemetry), but other
          # OTLP senders default to deltas; Prometheus wants totals.
          deltatocumulative = { };
          # Resource attributes (service.name, the agents' session, context
          # and repository) become labels on every point.
          "transform/labels".metric_statements = [{
            context = "datapoint";
            statements = [ ''merge_maps(datapoint.attributes, resource.attributes, "insert")'' ];
          }];

          # A journal entry's unit becomes its service.name (Loki's
          # service_name label), its priority a severity, its message the
          # body.
          "transform/journald".log_statements = [{
            context = "log";
            statements = [
              ''set(log.attributes["service.name"], log.body["_SYSTEMD_UNIT"]) where log.body["_SYSTEMD_UNIT"] != nil''
              ''set(log.attributes["service.name"], log.body["SYSLOG_IDENTIFIER"]) where log.attributes["service.name"] == nil and log.body["SYSLOG_IDENTIFIER"] != nil''
              ''set(log.attributes["service.name"], "journal") where log.attributes["service.name"] == nil''
              ''set(log.severity_text, "error") where log.body["PRIORITY"] == "0" or log.body["PRIORITY"] == "1" or log.body["PRIORITY"] == "2" or log.body["PRIORITY"] == "3"''
              ''set(log.severity_number, SEVERITY_NUMBER_ERROR) where log.severity_text == "error"''
              ''set(log.severity_text, "warn") where log.body["PRIORITY"] == "4"''
              ''set(log.severity_number, SEVERITY_NUMBER_WARN) where log.severity_text == "warn"''
              ''set(log.severity_text, "info") where log.body["PRIORITY"] == "5" or log.body["PRIORITY"] == "6"''
              ''set(log.severity_number, SEVERITY_NUMBER_INFO) where log.severity_text == "info"''
              ''set(log.severity_text, "debug") where log.body["PRIORITY"] == "7"''
              ''set(log.severity_number, SEVERITY_NUMBER_DEBUG) where log.severity_text == "debug"''
              ''set(log.body, log.body["MESSAGE"]) where log.body["MESSAGE"] != nil''
            ];
          }];

          # /var/log/fleet/orca-personal.log becomes service.name
          # fleet-orca-personal, its lines an error or warning when they say so.
          "transform/fleetlogs".log_statements = [{
            context = "log";
            statements = [
              ''set(log.attributes["service.name"], log.attributes["log.file.name"])''
              ''replace_pattern(log.attributes["service.name"], "^(.*)\\.log$", "fleet-$$1")''
              # Orca prints its pairing link, which grants full access to
              # the server: keep every link out of Loki, where the other
              # context and the tailnet can read it (`fleet pair` reads the
              # file itself).
              ''replace_pattern(log.body, "[a-z][a-z0-9+.-]*://[^\\s\"]+", "<link removed>") where IsMatch(log.attributes["log.file.name"], "^orca-")''
              ''set(log.severity_text, "error") where IsMatch(log.body, "(?i)\\b(error|fatal|panic|failed)\\b")''
              ''set(log.severity_number, SEVERITY_NUMBER_ERROR) where log.severity_text == "error"''
              ''set(log.severity_text, "warn") where log.severity_text != "error" and IsMatch(log.body, "(?i)\\b(warn|warning)\\b")''
              ''set(log.severity_number, SEVERITY_NUMBER_WARN) where log.severity_text == "warn"''
            ];
          }];

          # Moves service.name from each record to its resource, splitting
          # the batch by it, so Loki indexes every unit as its own stream.
          groupbyattrs.keys = [ "service.name" ];
        };

        exporters = {
          "otlphttp/prometheus".endpoint = "http://${local ports.prometheus}/api/v1/otlp";
          "otlphttp/loki".endpoint = "http://${local ports.loki}/otlp";
          "otlp/tempo" = {
            endpoint = local ports.tempoOtlp;
            tls.insecure = true;
          };
        };

        service = {
          extensions = [ "file_storage" ];
          telemetry.metrics.readers = [{
            pull.exporter.prometheus = {
              host = "127.0.0.1";
              port = ports.collectorMetrics;
            };
          }];
          pipelines = {
            metrics = {
              receivers = [ "otlp" ];
              processors = [ "memory_limiter" "deltatocumulative" "transform/labels" "batch" ];
              exporters = [ "otlphttp/prometheus" ];
            };
            "logs/otlp" = {
              receivers = [ "otlp" ];
              processors = [ "memory_limiter" "batch" ];
              exporters = [ "otlphttp/loki" ];
            };
            "logs/journald" = {
              receivers = [ "journald" ];
              processors = [ "memory_limiter" "transform/journald" "groupbyattrs" "batch" ];
              exporters = [ "otlphttp/loki" ];
            };
            "logs/fleet" = {
              receivers = [ "filelog" ];
              processors = [ "memory_limiter" "transform/fleetlogs" "groupbyattrs" "batch" ];
              exporters = [ "otlphttp/loki" ];
            };
            traces = {
              receivers = [ "otlp" ];
              processors = [ "memory_limiter" "batch" ];
              exporters = [ "otlp/tempo" ];
            };
          };
        };
      };
    };

    systemd.services.opentelemetry-collector = {
      # The journald receiver runs journalctl.
      path = [ pkgs.systemd ];
      after = [ "prometheus.service" "loki.service" "tempo.service" ];
      # The fleet logs belong to their context users (0600): read them
      # anyway. The capability bypasses read permission on every file of the
      # machine (keyring keys and /etc/nixos/secrets included), so whoever
      # controls the collector's config can read them; it grants no write.
      serviceConfig.AmbientCapabilities = [ "CAP_DAC_READ_SEARCH" ];
    };

    # --- Stores ------------------------------------------------------------

    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = ports.prometheus;
      retentionTime = cfg.metricsRetention;
      extraFlags = [
        # Where the collector sends the agents' metrics, with each
        # counter's start time recorded as a zero sample.
        "--web.enable-otlp-receiver"
        "--enable-feature=created-timestamp-zero-ingestion,promql-extended-range-selectors"
        # A guard for the disk, whatever the retention.
        "--storage.tsdb.retention.size=20GB"
      ];
      globalConfig = {
        scrape_interval = "15s";
        evaluation_interval = "15s";
      };
      scrapeConfigs =
        lib.mapAttrsToList (job: port: {
          job_name = job;
          static_configs = [{ targets = [ (local port) ]; }];
        }) {
          node = ports.node;
          systemd = ports.systemd;
          cadvisor = ports.cadvisor;
          prometheus = ports.prometheus;
          otelcol = ports.collectorMetrics;
          loki = ports.loki;
          tempo = ports.tempo;
          grafana = cfg.grafanaPort;
        }
        ++ lib.mapAttrsToList (name: url: {
          job_name = "statuspage-${name}";
          scrape_interval = "1m";
          metrics_path = "/probe";
          params.module = [ "statuspage" ];
          static_configs = [{
            targets = [ "${lib.removeSuffix "/" url}/api/v2/summary.json" ];
            labels.statuspage = name;
          }];
          relabel_configs = [
            { source_labels = [ "__address__" ]; target_label = "__param_target"; }
            { source_labels = [ "__param_target" ]; target_label = "instance"; }
            { target_label = "__address__"; replacement = local ports.json; }
          ];
        }) cfg.statusPages;
      rules = lib.optional (cfg.statusPages != { }) statusPageRules;
    };

    services.loki = {
      enable = true;
      configuration = {
        auth_enabled = false;
        server = {
          http_listen_address = "127.0.0.1";
          http_listen_port = ports.loki;
          grpc_listen_address = "127.0.0.1";
          grpc_listen_port = ports.lokiGrpc;
          log_level = "warn";
        };
        common = {
          path_prefix = config.services.loki.dataDir;
          instance_addr = "127.0.0.1";
          replication_factor = 1;
          ring.kvstore.store = "inmemory";
          storage.filesystem = {
            chunks_directory = "${config.services.loki.dataDir}/chunks";
            rules_directory = "${config.services.loki.dataDir}/rules";
          };
        };
        schema_config.configs = [{
          from = "2026-01-01";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index = { prefix = "index_"; period = "24h"; };
        }];
        limits_config = {
          retention_period = cfg.logsRetention;
          allow_structured_metadata = true;
          volume_enabled = true;
          discover_log_levels = true;
          # The agents' events carry whole prompts, tool output and API
          # bodies (up to 60 KiB each) as attributes.
          max_line_size = "1MB";
          max_structured_metadata_size = "1MB";
          max_structured_metadata_entries_count = 512;
          ingestion_rate_mb = 32;
          ingestion_burst_size_mb = 64;
          per_stream_rate_limit = "16MB";
          per_stream_rate_limit_burst = "32MB";
          max_query_series = 5000;
          # Labels Loki indexes besides its defaults (service.name...), so
          # each context's events are a stream of their own.
          otlp_config.resource_attributes.attributes_config = [{
            action = "index_label";
            attributes = [ "fleet.context" ];
          }];
        };
        compactor = {
          working_directory = "${config.services.loki.dataDir}/compactor";
          retention_enabled = true;
          delete_request_store = "filesystem";
        };
        analytics.reporting_enabled = false;
      };
    };

    services.tempo = {
      enable = true;
      settings = {
        server = {
          http_listen_address = "127.0.0.1";
          http_listen_port = ports.tempo;
          grpc_listen_address = "127.0.0.1";
          grpc_listen_port = ports.tempoGrpc;
          log_level = "warn";
        };
        distributor.receivers.otlp.protocols.grpc.endpoint = local ports.tempoOtlp;
        ingester.lifecycler.address = "127.0.0.1";
        storage.trace = {
          backend = "local";
          local.path = "/var/lib/tempo/traces";
          wal.path = "/var/lib/tempo/wal";
        };
        compactor.compaction.block_retention = cfg.logsRetention;
        # TraceQL metrics (rate, quantiles over spans) for the dashboards:
        # the local-blocks processor keeps recent spans queryable that way.
        metrics_generator = {
          storage.path = "/var/lib/tempo/generator/wal";
          traces_storage.path = "/var/lib/tempo/generator/traces";
          processor.local_blocks = {
            flush_to_storage = true;
            filter_server_spans = false;
          };
        };
        overrides.defaults.metrics_generator.processors = [ "local-blocks" ];
        # TraceQL metrics over as long as traces are kept, not Tempo's
        # default 3h: the Tools dashboard opens on 24h and can go further.
        query_frontend.metrics.max_duration = cfg.logsRetention;
        usage_report.reporting_enabled = false;
      };
    };

    # --- Grafana -----------------------------------------------------------

    systemd.services.fleet-grafana-secrets = {
      description = "fleet: create Grafana's admin password and secret key";
      before = [ "grafana.service" ];
      requiredBy = [ "grafana.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        UMask = "0077";
      };
      path = [ pkgs.coreutils pkgs.openssl ];
      script = ''
        mkdir -p ${grafanaSecrets}
        for f in admin-password secret-key; do
          [ -s ${grafanaSecrets}/$f ] || openssl rand -hex 24 > ${grafanaSecrets}/$f
        done
        chown -R grafana:grafana ${grafanaSecrets}
        chmod 0700 ${grafanaSecrets}
        chmod 0400 ${grafanaSecrets}/*
      '';
    };

    # gcx's system-wide configuration: a "fleet" context for this Grafana, with
    # no credentials, so agents read as the anonymous Viewer below and cannot
    # change anything. gcx cannot write here, so a user adds other Grafanas to
    # their own file, with the command in docs/operations.md.
    environment.etc."xdg/gcx/config.yaml".text = builtins.toJSON {
      version = 1;
      stacks.fleet.grafana = {
        server = "http://${local cfg.grafanaPort}";
        org-id = 1;
      };
      contexts.fleet.stack = "fleet";
      current-context = "fleet";
      # The package sets this too, but the commands gcx suggests in its hints
      # skip the wrapper.
      diagnostics.telemetry = "disabled";
    };

    services.grafana = {
      enable = true;
      settings = {
        server = {
          # Every interface, but the firewall opens the port on tailscale0 only.
          http_addr = "";
          http_port = cfg.grafanaPort;
          enable_gzip = true;
          # For the links in alerts: the machine's name on the tailnet
          # (module.nix's --hostname), which MagicDNS resolves. With MagicDNS
          # off, or another name, the links do not open.
          root_url = "http://fleet:${toString cfg.grafanaPort}/";
        };
        security = {
          admin_user = "admin";
          admin_password = "$__file{${grafanaSecrets}/admin-password}";
          secret_key = "$__file{${grafanaSecrets}/secret-key}";
          disable_gravatar = true;
          cookie_secure = false;
        };
        # Anyone on the tailnet sees every dashboard; changing them needs
        # the admin.
        "auth.anonymous" = {
          enabled = true;
          org_role = "Viewer";
        };
        users.allow_sign_up = false;
        analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
          feedback_links_enabled = false;
        };
        news.news_feed_enabled = false;
        dashboards.default_home_dashboard_path = "${dashboards}/fleet/machine.json";
      };

      provision = {
        enable = true;
        datasources.settings = {
          apiVersion = 1;
          prune = true;
          datasources = [
            {
              name = "Prometheus";
              uid = "prometheus";
              type = "prometheus";
              url = "http://${local ports.prometheus}";
              isDefault = true;
              jsonData = {
                timeInterval = "15s";
                prometheusType = "Prometheus";
              };
            }
            {
              name = "Loki";
              uid = "loki";
              type = "loki";
              url = "http://${local ports.loki}";
              jsonData.maxLines = 5000;
            }
            {
              name = "Tempo";
              uid = "tempo";
              type = "tempo";
              url = "http://${local ports.tempo}";
              jsonData = {
                tracesToLogsV2 = {
                  datasourceUid = "loki";
                  filterByTraceID = false;
                  spanStartTimeShift = "-5m";
                  spanEndTimeShift = "5m";
                };
                nodeGraph.enabled = true;
              };
            }
          ];
        };
        dashboards.settings = {
          apiVersion = 1;
          providers = [{
            name = "fleet";
            type = "file";
            disableDeletion = true;
            allowUiUpdates = false;
            options = {
              path = dashboards;
              foldersFromFilesStructure = true;
            };
          }];
        };
      };
    };

    # Through the tailnet only: tailscale0 is trusted, nothing else opens it.
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ cfg.grafanaPort ];
  })

  # Each context's subscription usage (nix/plan-usage.sh), every minute.
  (lib.mkIf (config.fleet.enable && cfg.enable) {
    systemd.services = lib.mapAttrs' (ctx: c: lib.nameValuePair "fleet-plan-usage-${ctx}" {
      description = "fleet: send ${ctx}'s plan usage to the collector";
      after = [ "orca-serve-${ctx}.service" "opentelemetry-collector.service" ];
      environment = {
        FLEET_CONTEXT = ctx;
        FLEET_OTLP_ENDPOINT = otlpEndpoint;
      };
      serviceConfig = {
        Type = "oneshot";
        User = ctx;
        Slice = "user-${toString c.uid}.slice";
        ExecStart = lib.getExe planUsage;
        # Holds the last error logged, so a repeat is not logged every minute.
        RuntimeDirectory = "fleet-plan-usage-${ctx}";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = true;
      };
    }) contexts;
    systemd.timers = lib.mapAttrs' (ctx: _: lib.nameValuePair "fleet-plan-usage-${ctx}" {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "1min";
      };
    }) contexts;
  })

  # How the repositories with a crew do on GitHub (nix/github-stats.sh). It
  # exits at once in a context without crews.
  (lib.mkIf (config.fleet.enable && cfg.enable) {
    systemd.services = lib.mapAttrs' (ctx: c: lib.nameValuePair "fleet-github-stats-${ctx}" {
      description = "fleet: send ${ctx}'s crews' GitHub figures to the collector";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" "fleet-keyring-${ctx}.service" "opentelemetry-collector.service" ];
      environment = {
        # gh finds its token in the keyring as well as in hosts.yml.
        DBUS_SESSION_BUS_ADDRESS = "unix:path=/run/user/${toString c.uid}/bus";
        FLEET_CONTEXT = ctx;
        FLEET_OTLP_ENDPOINT = otlpEndpoint;
      };
      serviceConfig = {
        Type = "oneshot";
        User = ctx;
        Slice = "user-${toString c.uid}.slice";
        TimeoutStartSec = "5min";
        ExecStart = lib.getExe githubStats;
      };
    }) contexts;
    systemd.timers = lib.mapAttrs' (ctx: _: lib.nameValuePair "fleet-github-stats-${ctx}" {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "3min";
        OnUnitActiveSec = "15min";
      };
    }) contexts;
  })

  # Alerts, to Discord (nix/monitoring/alerts.nix). The rules are always
  # there, in Grafana's Alerting page; they reach Discord once `fleet alerts`
  # sets a channel's webhook.
  (lib.mkIf (config.fleet.enable && cfg.enable) {
    services.grafana.provision.alerting = {
      rules.settings = alerts.rules;
      templates.settings = alerts.templates;
      contactPoints.path = "${alertingDir}/contact-points.yaml";
      policies.path = "${alertingDir}/policies.yaml";
    };

    systemd.services.fleet-grafana-alerting = {
      description = "fleet: provision Grafana's Discord channels";
      before = [ "grafana.service" ];
      requiredBy = [ "grafana.service" ];
      # Restarting Grafana (as fleet alerts does) rewrites the channels.
      partOf = [ "grafana.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe grafanaAlerting;
      };
    };

    systemd.tmpfiles.rules = [ "d ${discordDir} 0750 root grafana -" ];
  })

  # The daily summary (nix/daily-summary.sh).
  (lib.mkIf (config.fleet.enable && cfg.enable) {
    systemd.services.fleet-daily-summary = {
      description = "fleet: post the daily summary to Discord";
      # Only once `fleet alerts` has set the summary channel.
      unitConfig.ConditionFileNotEmpty = "${discordDir}/summary";
      after = [ "prometheus.service" "loki.service" ];
      environment = {
        FLEET_PROMETHEUS = "http://${local ports.prometheus}";
        FLEET_LOKI = "http://${local ports.loki}";
        FLEET_GRAFANA_PORT = toString cfg.grafanaPort;
      };
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        LoadCredential = "webhook:${discordDir}/summary";
        ExecStart = lib.getExe dailySummary;
      };
    };
    systemd.timers.fleet-daily-summary = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.summaryAt;
        Persistent = true;
      };
    };
  })
  ];
}
