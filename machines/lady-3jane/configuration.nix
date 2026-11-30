# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  lib,
  self,
  pkgs,
  ...
}:
let
  inherit (self.inputs) destiny-config nixos-hardware;

  enableSecureBoot = true;

  familyUserNames = builtins.attrNames destiny-config.lib.usergroups.familyUsers;
in
{
  imports = [
    nixos-hardware.nixosModules.lenovo-thinkpad-t480s

    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = !enableSecureBoot;
  boot.lanzaboote.enable = enableSecureBoot;

  clan-destiny = {
    ai-agents.ssh-ca.requester = {
      enable = true;
      user = "kal";
    };
    usergroups.createNormalUsers = familyUserNames;
    vault-client.enable = true;
    # `thinkpad_acpi` takes a free percentage and the EC keeps the pair.
    batteryChargeLimit = {
      enable = true;
      startPercent = 75;
      stopPercent = 80;
    };
  };

  nix.settings.max-jobs = lib.mkForce 0; # remote builds only

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
