# The VPS itself: CPU, memory, disk, network and the signs of a machine in
# trouble (pressure, OOM kills, a disk filling up, the tailnet down).
{ lib, d, ... }:

let
  cores = ''count(node_cpu_seconds_total{mode="idle"})'';
  realFs = ''fstype=~"ext4|xfs|btrfs|zfs|vfat"'';
  realDisk = ''device!~"loop.*|ram.*|zram.*|dm-.*|sr.*"'';
  realNic = ''device!~"lo|veth.*|docker.*|br-.*"'';
  rate = m: "rate(${m}[$__rate_interval])";
in
d.dashboard {
  uid = "fleet-machine";
  time = "now-12h";
  title = "Machine";
  description = "The VPS: CPU, memory, disk, network and its warning signs.";
  tags = [ "fleet" ];
  links = d.tagLinks "fleet";
  panels = [
    (d.row "Now")
    (d.gauge {
      title = "CPU busy";
      description = "Share of all cores not idle.";
      targets = [ (d.prom ''100 * (1 - avg(${rate ''node_cpu_seconds_total{mode="idle"}''}))'' "") ];
    })
    (d.gauge {
      title = "Memory";
      description = "Memory not available to new programs (MemAvailable).";
      targets = [ (d.prom "100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)" "") ];
      thresholds = d.greenToRed 80 92;
    })
    (d.gauge {
      title = "Swap";
      targets = [ (d.prom "100 * (1 - node_memory_SwapFree_bytes / clamp_min(node_memory_SwapTotal_bytes, 1))" "") ];
      thresholds = d.greenToRed 30 70;
    })
    (d.gauge {
      title = "Disk /";
      targets = [ (d.prom ''100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})'' "") ];
      thresholds = d.greenToRed 80 90;
    })
    (d.stat {
      title = "Disk full in";
      description = "Days until / is full at the pace of the last 7 days. 365 means not filling up.";
      targets = [ (d.prom ''clamp_max(node_filesystem_avail_bytes{mountpoint="/"} / clamp_min(-deriv(node_filesystem_avail_bytes{mountpoint="/"}[7d]), 1e-9) / 86400, 365)'' "") ];
      unit = "d";
      decimals = 0;
      h = 5;
      thresholds = d.redToGreen 7 30;
      graph = false;
    })
    (d.stat {
      title = "Load/core";
      description = "5-minute load average divided by the cores; above 1 the CPU is queueing work.";
      targets = [ (d.prom "node_load5 / scalar(${cores})" "") ];
      decimals = 2;
      h = 5;
      thresholds = d.greenToRed 0.8 1.5;
    })
    (d.stat {
      title = "Uptime";
      targets = [ (d.prom "time() - node_boot_time_seconds" "") ];
      unit = "dtdurations";
      graph = false;
      w = 4;
    })
    (d.stat {
      title = "Tailnet";
      description = "Whether the tailscale0 interface is up: Orca and Grafana are reachable only through it.";
      targets = [ (d.prom ''max(node_network_carrier{device="tailscale0"}) or vector(0)'' "") ];
      mappings = d.valueMappings { "1" = [ "Up" "green" ]; "0" = [ "Down" "red" ]; };
      graph = false;
      colorMode = "background";
    })
    (d.stat {
      title = "Failed units";
      targets = [ (d.prom ''count(systemd_unit_state{state="failed"} == 1) or vector(0)'' "") ];
      thresholds = d.greenToRed 1 1;
      graph = false;
      colorMode = "background";
    })
    (d.stat {
      title = "Clock synced";
      targets = [ (d.prom "node_timex_sync_status" "") ];
      mappings = d.valueMappings { "1" = [ "Yes" "green" ]; "0" = [ "No" "red" ]; };
      graph = false;
    })
    (d.stat {
      title = "OOM kills";
      description = "Processes the kernel killed for lack of memory in the last 24 h.";
      targets = [ (d.prom "increase(node_vmstat_oom_kill[24h])" "") ];
      decimals = 0;
      thresholds = d.greenToRed 1 1;
      graph = false;
    })
    (d.stat {
      title = "Cores / RAM";
      targets = [
        (d.prom cores "cores")
        (d.prom "node_memory_MemTotal_bytes / 2^30" "GiB")
      ];
      decimals = 0;
      graph = false;
      textMode = "value_and_name";
    })

    (d.row "CPU")
    (d.timeseries {
      title = "CPU by mode";
      description = "Share of the machine's CPU, idle left out. iowait is time waiting for the disk; steal, time the hypervisor gave to other VMs.";
      targets = [ (d.prom ''sum by (mode) (${rate ''node_cpu_seconds_total{mode!="idle"}''}) / scalar(${cores}) * 100'' "{{mode}}") ];
      unit = "percent";
      stack = true;
      fill = 40;
      max = 100;
    })
    (d.timeseries {
      title = "Load average";
      description = "Runnable and waiting tasks; the dashed line is the number of cores.";
      targets = [
        (d.prom "node_load1" "1 min")
        (d.prom "node_load5" "5 min")
        (d.prom "node_load15" "15 min")
        (d.prom cores "cores")
      ];
      overrides = [ (d.override "cores" { "custom.lineStyle" = { fill = "dash"; dash = [ 10 10 ]; }; "custom.fillOpacity" = 0; color = { mode = "fixed"; fixedColor = "red"; }; }) ];
    })
    (d.timeseries {
      title = "Pressure (PSI)";
      description = "Share of time some task waited for CPU, memory or IO. Sustained memory or IO pressure means the machine is short of it.";
      targets = [
        (d.prom (rate "node_pressure_cpu_waiting_seconds_total") "CPU")
        (d.prom (rate "node_pressure_memory_waiting_seconds_total") "memory")
        (d.prom (rate "node_pressure_io_waiting_seconds_total") "IO")
      ];
      unit = "percentunit";
      fill = 0;
    })
    (d.timeseries {
      title = "Processes";
      targets = [
        (d.prom "node_procs_running" "running")
        (d.prom "node_procs_blocked" "blocked on IO")
        (d.prom "node_processes_threads" "threads")
      ];
      overrides = [ (d.override "threads" { "custom.axisPlacement" = "right"; }) ];
      fill = 0;
    })

    (d.row "Memory")
    (d.timeseries {
      title = "Memory";
      targets = [
        (d.prom "node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes" "used")
        (d.prom "node_memory_Cached_bytes + node_memory_Buffers_bytes + node_memory_SReclaimable_bytes" "cache and buffers")
        (d.prom "node_memory_MemFree_bytes" "free")
      ];
      unit = "bytes";
      stack = true;
      fill = 40;
    })
    (d.timeseries {
      title = "Swap and OOM kills";
      targets = [
        (d.prom "node_memory_SwapTotal_bytes - node_memory_SwapFree_bytes" "swap used")
        (d.prom "(${rate "node_vmstat_pswpin"} + ${rate "node_vmstat_pswpout"}) * 4096" "swap traffic /s")
        (d.prom "increase(node_vmstat_oom_kill[5m])" "OOM kills")
      ];
      unit = "bytes";
      overrides = [ (d.override "OOM kills" { unit = "short"; "custom.drawStyle" = "bars"; "custom.axisPlacement" = "right"; color = { mode = "fixed"; fixedColor = "red"; }; }) ];
    })

    (d.row "Disk")
    (lib.recursiveUpdate (d.bargauge {
      title = "Filesystems used";
      targets = [ (d.promInstant "100 * (1 - node_filesystem_avail_bytes{${realFs}} / node_filesystem_size_bytes{${realFs}})" "{{mountpoint}}") ];
      thresholds = d.greenToRed 80 90;
      w = 6;
    }) { options.text = { titleSize = 14; valueSize = 20; }; })
    (d.timeseries {
      title = "Free on / and the 7-day forecast";
      description = "The dashed line is where free space would be in 7 days at the pace of the last day.";
      targets = [
        (d.prom ''node_filesystem_avail_bytes{mountpoint="/"}'' "free")
        (d.prom ''clamp_min(predict_linear(node_filesystem_avail_bytes{mountpoint="/"}[1d], 7 * 86400), 0)'' "in 7 days")
      ];
      unit = "bytes";
      min = 0;
      w = 12;
      overrides = [ (d.override "in 7 days" { "custom.lineStyle" = { fill = "dash"; dash = [ 10 10 ]; }; "custom.fillOpacity" = 0; }) ];
    })
    (lib.recursiveUpdate (d.bargauge {
      title = "Inodes used";
      targets = [ (d.promInstant "100 * (1 - node_filesystem_files_free{${realFs}} / node_filesystem_files{${realFs}})" "{{mountpoint}}") ];
      thresholds = d.greenToRed 80 90;
      w = 6;
    }) { options.text = { titleSize = 14; valueSize = 20; }; })
    (d.timeseries {
      title = "Disk throughput";
      description = "Reads up, writes down.";
      targets = [
        (d.prom (rate "node_disk_read_bytes_total{${realDisk}}") "read {{device}}")
        (d.prom (rate "node_disk_written_bytes_total{${realDisk}}") "write {{device}}")
      ];
      unit = "Bps";
      w = 8;
      overrides = [ (d.override "/write.*/" { "custom.transform" = "negative-Y"; }) ];
    })
    (d.timeseries {
      title = "Disk IOPS";
      targets = [
        (d.prom (rate "node_disk_reads_completed_total{${realDisk}}") "read {{device}}")
        (d.prom (rate "node_disk_writes_completed_total{${realDisk}}") "write {{device}}")
      ];
      unit = "iops";
      w = 8;
      overrides = [ (d.override "/write.*/" { "custom.transform" = "negative-Y"; }) ];
    })
    (d.timeseries {
      title = "Disk busy";
      description = "Share of time the disk had IO in flight. Near 100% it is the bottleneck.";
      targets = [ (d.prom (rate "node_disk_io_time_seconds_total{${realDisk}}") "{{device}}") ];
      unit = "percentunit";
      max = 1;
      w = 8;
    })

    (d.row "Network")
    (d.timeseries {
      title = "Traffic";
      description = "Received up, sent down.";
      targets = [
        (d.prom "${rate "node_network_receive_bytes_total{${realNic}}"} * 8" "in {{device}}")
        (d.prom "${rate "node_network_transmit_bytes_total{${realNic}}"} * 8" "out {{device}}")
      ];
      unit = "bps";
      overrides = [ (d.override "/out .*/" { "custom.transform" = "negative-Y"; }) ];
    })
    (d.timeseries {
      title = "Errors and drops";
      targets = [
        (d.prom "sum by (device) (${rate "node_network_receive_errs_total{${realNic}}"} + ${rate "node_network_transmit_errs_total{${realNic}}"})" "errors {{device}}")
        (d.prom "sum by (device) (${rate "node_network_receive_drop_total{${realNic}}"} + ${rate "node_network_transmit_drop_total{${realNic}}"})" "drops {{device}}")
      ];
      unit = "pps";
      w = 6;
    })
    (d.timeseries {
      title = "TCP";
      targets = [
        (d.prom "node_netstat_Tcp_CurrEstab" "established")
        (d.prom "node_sockstat_TCP_tw" "time wait")
        (d.prom (rate "node_netstat_TcpExt_ListenDrops") "listen drops /s")
      ];
      w = 6;
      fill = 0;
    })

    (d.row "System")
    (d.timeseries {
      title = "Open files";
      # Not the limit: file-max is usually unlimited (about 9.2e18), which
      # would flatten the open count onto zero.
      targets = [ (d.prom "node_filefd_allocated" "open") ];
      w = 8;
      fill = 0;
    })
    (d.timeseries {
      title = "Context switches and interrupts";
      targets = [
        (d.prom (rate "node_context_switches_total") "context switches")
        (d.prom (rate "node_intr_total") "interrupts")
      ];
      unit = "ops";
      w = 8;
      fill = 0;
    })
    (d.timeseries {
      title = "Forks";
      description = "New processes per second: agents running builds and tests show up here.";
      targets = [ (d.prom (rate "node_forks_total") "forks") ];
      unit = "ops";
      w = 8;
    })
  ];
}
