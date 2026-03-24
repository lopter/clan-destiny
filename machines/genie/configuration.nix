{ self, config, ... }:
let
  inherit (self.inputs) destiny-core home-manager;
  inherit (config.clan-destiny.typed-tags) knownHosts;
  hostName = config.networking.hostName;
  hostDetails = knownHosts.${hostName};
in
{
  imports = [
    home-manager.darwinModules.home-manager

    self.darwinModules.home-kal
    self.darwinModules.home-kal-darwin
    self.darwinModules.nix-settings
    self.darwinModules.nixpkgs
    self.darwinModules.remote-builder
    self.darwinModules.syncthing-users-vars
    self.darwinModules.typed-tags
  ];

  # Replicated from shared.nix:
  nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");
  clan.core = {
    networking.targetHost = "kal@${hostDetails.endPoint}";
  };

  clan-destiny.remote-builder-client = {
    enable = true;
    servers = {
      wks-sfo-wintermute = {
        sshHostname = knownHosts.wks-sfo-wintermute.endPoint;
        systems = [ "x86_64-linux" ];
        supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
        maxJobs = 32;
      };
    };
  };

  nixpkgs.hostPlatform = "aarch64-darwin";

  nix.linux-builder = {
    enable = true;
    systems = [ "aarch64-linux" ];
    maxJobs = 4;
  };

  system.configurationRevision = self.rev or self.dirtyRev or null;
  system.stateVersion = 6;
}
