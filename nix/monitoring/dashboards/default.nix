# The dashboards Grafana provisions, one JSON file each, in a folder per
# subdirectory (Grafana shows the folders by those names).
{ lib, pkgs, contexts }:

let
  d = import ./lib.nix { inherit lib; };
  args = { inherit lib d contexts; };
  dashboards = {
    "fleet/machine" = import ./machine.nix args;
    "fleet/services" = import ./services.nix args;
  };
in
pkgs.runCommand "fleet-grafana-dashboards" { } (lib.concatStrings (lib.mapAttrsToList (path: dash: ''
  mkdir -p $out/${dirOf path}
  cp ${pkgs.writeText "${baseNameOf path}.json" (builtins.toJSON dash)} $out/${path}.json
'') dashboards))
