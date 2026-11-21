# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  self,
  ...
}:
let
  owner = self.lib.ci.ownership.ownerOf config.networking.hostName;
in
{
  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = true;

  clan-destiny = {
    usergroups.createNormalUsers = lib.optional (owner != null) owner;
    # `thinkpad_acpi` takes a free percentage and the EC keeps the pair.
    batteryChargeLimit = {
      enable = true;
      startPercent = 75;
      stopPercent = 80;
    };
  };

  networking.hostId = "3f8d40ad";

  nix.settings.max-jobs = lib.mkForce 0; # remote builds only

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
