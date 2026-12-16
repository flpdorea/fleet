# Panels and annotations for the status pages json_exporter reads
# (fleet.monitoring.statusPages). `pages` is a regex over the statuspage
# label: "claude", or "$statuspage" on a dashboard with that variable.
{ lib, d }:

rec {
  indicatorMappings = d.valueMappings {
    "0" = [ "Operational" "green" ];
    "1" = [ "Minor" "yellow" ];
    "2" = [ "Major" "orange" ];
    "3" = [ "Critical" "red" ];
  };
  componentMappings = d.valueMappings {
    "0" = [ "Operational" "green" ];
    "1" = [ "Maintenance" "blue" ];
    "2" = [ "Degraded" "yellow" ];
    "3" = [ "Partial outage" "orange" ];
    "4" = [ "Major outage" "red" ];
  };

  link = {
    title = "Status pages";
    url = "/d/fleet-status?\${__url_time_range}";
  };

  # The overall state of each page, as the page itself sums it up.
  status = { pages, w ? 24, h ? 4, title ? "Status pages" }: (d.stat {
    inherit title w h;
    description = "What each status page says now, overall. A page Prometheus cannot read shows nothing.";
    targets = [ (d.promInstant ''statuspage:status:severity{statuspage=~"${pages}"}'' "{{statuspage}}") ];
    mappings = indicatorMappings;
    thresholds = d.steps [ [ "green" null ] [ "yellow" 1 ] [ "orange" 2 ] [ "red" 3 ] ];
    graph = false;
    textMode = "value_and_name";
    colorMode = "background";
    links = [ link ];
  });

  components = { pages, w ? 24, h ? 10, legend ? "{{component}}" }: d.stateTimeline {
    title = "Components";
    description = "Each component's state over time, as its status page reported it.";
    # Without the parenthesised part ("Claude API (api.anthropic.com)"
    # becomes "Claude API"), so the labels fit; two that end up alike merge
    # into their worse state.
    targets = [ (d.prom ''max by (statuspage, component) (label_replace(statuspage:component:severity{statuspage=~"${pages}", is_group="false", component!~"Visit .*"}, "component", "$1", "component", "(.*?) \\(.*\\)"))'' legend) ];
    mappings = componentMappings;
    thresholds = d.steps [ [ "green" null ] [ "blue" 1 ] [ "yellow" 2 ] [ "orange" 3 ] [ "red" 4 ] ];
    inherit w h;
  };

  incidents = { pages, w ? 12, h ? 8 }: d.table {
    title = "Open incidents";
    description = "Incidents the pages have not resolved yet, and the page's own link to each.";
    targets = [ (d.promTable ''statuspage:incident:impact{statuspage=~"${pages}"}'') ];
    columns = [
      { name = "statuspage"; as = "Page"; }
      { name = "incident"; as = "Incident"; }
      { name = "state"; as = "State"; }
      { name = "Value"; as = "Impact"; }
      { name = "link"; as = "Link"; }
    ];
    mappings = indicatorMappings;
    cellType = "color-text";
    thresholds = d.steps [ [ "green" null ] [ "yellow" 1 ] [ "orange" 2 ] [ "red" 3 ] ];
    overrides = [ (d.override "Link" { links = [ { title = "Open"; url = "\${__value.raw}"; targetBlank = true; } ]; }) ];
    noValue = "No open incident";
    inherit w h;
  };

  maintenances = { pages, w ? 12, h ? 8 }: d.table {
    title = "Maintenance";
    description = "Scheduled and running maintenance windows.";
    targets = [ (d.promTable ''statuspage_maintenance_info{statuspage=~"${pages}", state!="completed"}'') ];
    columns = [
      { name = "statuspage"; as = "Page"; }
      { name = "maintenance"; as = "Maintenance"; }
      { name = "state"; as = "State"; }
      { name = "link"; as = "Link"; }
    ];
    overrides = [ (d.override "Link" { links = [ { title = "Open"; url = "\${__value.raw}"; targetBlank = true; } ]; }) ];
    noValue = "None scheduled";
    inherit w h;
  };

  # Each incident as a region on the time series panels.
  annotations = { pages, name ? "Incidents" }: [{
    inherit name;
    datasource = d.ds.prometheus;
    enable = true;
    iconColor = "red";
    expr = ''max by (statuspage, incident) (statuspage:incident:impact{statuspage=~"${pages}"})'';
    step = "1m";
    titleFormat = "{{statuspage}}: {{incident}}";
    textFormat = "";
    tagKeys = "statuspage";
  }];
}
