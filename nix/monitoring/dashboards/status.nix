# The status pages of the services the fleet depends on (Claude, GitHub,
# and whatever else fleet.monitoring.statusPages lists).
{ s, d, ... }:

let pages = "$statuspage"; in
d.dashboard {
  uid = "fleet-status";
  time = "now-7d";
  refresh = "1m";
  title = "Status pages";
  description = "What the status pages of the services the fleet depends on say, now and over time.";
  tags = [ "fleet" ];
  links = d.tagLinks "fleet";
  variables = [
    (d.queryVar { name = "statuspage"; label = "Page"; query = "label_values(statuspage_status_info, statuspage)"; })
  ];
  annotations = s.annotations { inherit pages; };
  panels = [
    (s.status { inherit pages; })
    (s.components { inherit pages; h = 16; })
    (s.incidents { inherit pages; })
    (s.maintenances { inherit pages; })
    (d.stateTimeline {
      title = "Read by Prometheus";
      description = "Whether Prometheus could read each page: a gap in the other panels is the page, or the network, not answering.";
      targets = [ (d.prom ''max by (statuspage) (up{job=~"statuspage-.*", statuspage=~"${pages}"})'' "{{statuspage}}") ];
      mappings = d.valueMappings { "1" = [ "Read" "green" ]; "0" = [ "Unreachable" "red" ]; };
      h = 4;
    })
  ];
}
