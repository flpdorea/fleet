{
  description = "fleet: headless Orca and its orchestration skills on a NixOS VPS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    # Anthropic's public skills; fleet installs skill-creator from it.
    anthropic-skills = {
      url = "github:anthropics/skills";
      flake = false;
    };
    # Matt Pocock's skills; fleet installs the ones listed in nix/module.nix.
    mattpocock-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };
  };

  outputs =
    { self, nixpkgs, anthropic-skills, mattpocock-skills, ... }:
    {
      nixosModules.default = import ./nix/module.nix { inherit self anthropic-skills mattpocock-skills; };

      # The agents fleet packages itself (pkgs/); the module builds them with
      # the machine's nixpkgs, these are for CI and the update workflow.
      # Claude Code is unfree, as the module allows too.
      packages.x86_64-linux = import ./pkgs {
        pkgs = import nixpkgs { system = "x86_64-linux"; config.allowUnfree = true; };
      };

      # Minimal machine used only by CI to evaluate the module without a real VPS.
      nixosConfigurations.ci = nixpkgs.lib.nixosSystem {
        modules = [
          self.nixosModules.default
          {
            nixpkgs.hostPlatform = "x86_64-linux";
            fleet.enable = true;
            fleet.authorizedKeys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA ci" ];
            boot.loader.grub.devices = [ "nodev" ];
            fileSystems."/" = { device = "/dev/vda1"; fsType = "ext4"; };
            system.stateVersion = "26.05";
          }
        ];
      };
    };
}
