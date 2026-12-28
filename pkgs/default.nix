# The agents fleet packages itself, from their upstream releases, for
# x86_64-linux, and fleet's Orca plugin. Each package's source.json holds its version and hash;
# .github/workflows/packages.yml bumps them.
{ pkgs }:

{
  orca = pkgs.callPackage ./orca/package.nix { };
  claude-code = pkgs.callPackage ./claude-code/package.nix { };
  agent-browser = pkgs.callPackage ./agent-browser/package.nix { };
  gcx = pkgs.callPackage ./gcx/package.nix { };
  orca-otel-exporter = pkgs.callPackage ./orca-otel-exporter/package.nix { };
}
