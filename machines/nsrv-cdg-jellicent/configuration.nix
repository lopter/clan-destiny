# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ lib, self, ... }:
let
  inherit (self.inputs) nixos-hardware;
in
{
  imports = [
    nixos-hardware.nixosModules.aoostar-r1-n100

    ./clan-test.nix
  ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  clan-destiny = {
    ai-agents.ssh-ca.host.enable = true;
    nginx.nixos-proxy-cache.enable = true;
    postgresql = {
      storage.manage = "btrfs-subvolume";
      # Downstream: grafana's module does not create its DB/role, so it must be
      # provisioned here (peer auth; service user "grafana"). immich/paperless
      # self-provision and must NOT be listed.
      #   databases = [ { name = "grafana"; } ];
    };
  };

  networking.useDHCP = true;

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  services = {
    tailscale.enable = true;
  };

}
