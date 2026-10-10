# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ self, config, lib, ... }:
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
    self.darwinModules.syncthing-users-vars
    self.darwinModules.typed-tags
  ];

  # Replicated from shared.nix:
  nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");
  clan.core = {
    networking.targetHost = "kal@${hostDetails.endPoint}";
  };

  # Replicated from ssh.nix:
  programs.ssh.knownHosts =
    let
      cleanAttrs = _: details: {
        inherit (details) hostNames;
        publicKey = details.sshPubKey;
      };
    in
      lib.pipe knownHosts [
        (lib.filterAttrs (_: details: details.sshPubKey != null))
        (builtins.mapAttrs cleanAttrs)
      ];

  nixpkgs.hostPlatform = "aarch64-darwin";

  # aarch64-linux is built here, in the nix-darwin linux-builder VM.
  # x86_64-linux comes from wks-sfo-wintermute: there is no reason to pay for
  # binfmt emulation of a system a remote builder runs natively.
  nix.linux-builder = {
    enable = true;
    systems = [ "aarch64-linux" ];
    maxJobs = 4;
  };

  system.configurationRevision = self.rev or self.dirtyRev or null;
  system.stateVersion = 6;
}
