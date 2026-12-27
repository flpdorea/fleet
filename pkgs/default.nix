# The agents fleet packages itself, from their upstream releases, for
# x86_64-linux. Each package's source.json holds its version and hash;
# .github/workflows/update-packages.yml bumps them.
{ pkgs }:

{
  orca = pkgs.callPackage ./orca/package.nix { };
  claude-code = pkgs.callPackage ./claude-code/package.nix { };
  agent-browser = pkgs.callPackage ./agent-browser/package.nix { };
}
