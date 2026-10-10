# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ ... }:
{
  nixpkgs.hostPlatform = "x86_64-linux";

  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = true;

  networking.hostId = "1f6d665d";

  nix.settings = {
    substituters = [
      "http://nixos-cache-cfr.kalessin.fr/"
    ];
    trusted-substituters = [
      "http://nixos-cache-cfr.kalessin.fr/"
    ];
  };

  services = {
    tailscale.enable = true;
  };
}
