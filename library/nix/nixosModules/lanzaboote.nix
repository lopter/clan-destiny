# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (self.inputs) lanzaboote;

  enabled = config.boot.lanzaboote.enable;
in
{
  imports = [
    lanzaboote.nixosModules.lanzaboote
  ];

  config = lib.mkIf enabled {
    assertions = [
      {
        assertion = config.boot.swraid.enable == false;
        message = ''
          lanzaboote (secure boot) cannot be used on an MD array.
        '';
      }
    ];

    boot = {
      # Next setting is also set to true by clan-core, note that it
      # cannot be used if booting off a RAID array managed with md.
      initrd.systemd.enable = true;
      # Generate pkiBundle with:
      #
      # sudo mkdir /etc/secureboot
      # sudo nix run 'nixpkgs#sbctl' create-keys
      lanzaboote.pkiBundle = "/var/lib/sbctl";
      loader.systemd-boot.enable = lib.mkForce false; # lanzaboote replaces it.
    };

    environment.systemPackages = [ pkgs.sbctl ];
  };
}
