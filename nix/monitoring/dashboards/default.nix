# The dashboards Grafana provisions, one JSON file each, in a folder per
# subdirectory (Grafana shows the folders by those names).
{ lib, pkgs, contexts }:

let
  d = import ./lib.nix { inherit lib; };
  c = import ./claude/common.nix { inherit lib d; };
  s = import ./statuspage.nix { inherit lib d; };
  args = { inherit lib d c s contexts; };
  dashboards = {
    "fleet/goals" = import ./goals.nix args;
    "fleet/machine" = import ./machine.nix args;
    "fleet/services" = import ./services.nix args;
    "fleet/status" = import ./status.nix args;
    "claude/overview" = import ./claude/overview.nix args;
    "claude/usage" = import ./claude/usage.nix args;
    "claude/efficiency" = import ./claude/efficiency.nix args;
    "claude/tools" = import ./claude/tools.nix args;
    "claude/extensions" = import ./claude/extensions.nix args;
    "claude/api" = import ./claude/api.nix args;
    "claude/rhythm" = import ./claude/rhythm.nix args;
    "claude/conversations" = import ./claude/conversations.nix args;
    "orca/bots" = import ./orca/bots.nix args;
  };
  laidOut = lib.attrValues dashboards;
in
pkgs.runCommand "fleet-grafana-dashboards" {
  # panel <dashboard uid> <panel title>: the annotations that tie an alert
  # rule to that panel (the last one of that title), so its notifications
  # link to it. Fails the build if the dashboard or panel is gone.
  passthru.panel = uid: title:
    let
      dash = lib.findFirst (x: x.uid == uid) (throw "alerts: no dashboard ${uid}") laidOut;
      matches = lib.filter (p: p.type != "row" && (p.title or "") == title) dash.panels;
    in
    if matches == [ ] then throw "alerts: no panel '${title}' in ${uid}"
    else { __dashboardUid__ = uid; __panelId__ = toString (lib.last matches).id; };
} (lib.concatStrings (lib.mapAttrsToList (path: dash: ''
  mkdir -p $out/${dirOf path}
  cp ${pkgs.writeText "${baseNameOf path}.json" (builtins.toJSON dash)} $out/${path}.json
'') dashboards))
