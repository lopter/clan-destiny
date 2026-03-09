{ self, lib, config, ... }:
let
  inherit (self.inputs) destiny-core destiny-config home-manager;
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
    self.darwinModules.syncthing-users-vars
    self.darwinModules.typed-tags
  ];

  # Replicated from shared.nix:
  nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");
  clan.core = {
    networking.targetHost = "kal@${hostDetails.endPoint}";
  };

  nixpkgs.hostPlatform = "aarch64-darwin";
  system.configurationRevision = self.rev or self.dirtyRev or null;
  system.stateVersion = 6;
}
