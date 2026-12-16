# The dashboards Grafana provisions, one JSON file each, in a folder per
# subdirectory (Grafana shows the folders by those names).
{ lib, pkgs, contexts }:

let
  d = import ./lib.nix { inherit lib; };
  c = import ./claude/common.nix { inherit lib d; };
  s = import ./statuspage.nix { inherit lib d; };
  args = { inherit lib d c s contexts; };
  dashboards = {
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
  };
in
pkgs.runCommand "fleet-grafana-dashboards" { } (lib.concatStrings (lib.mapAttrsToList (path: dash: ''
  mkdir -p $out/${dirOf path}
  cp ${pkgs.writeText "${baseNameOf path}.json" (builtins.toJSON dash)} $out/${path}.json
'') dashboards))
