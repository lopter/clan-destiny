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
  inherit (self.lib) diskById;
  inherit (config.clan-destiny.typed-tags) interfacesByRole;
  inherit (config.lib.clan-destiny) usergroups;

  familyUserNames = builtins.attrNames usergroups.familyUsers;
in
{
  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  # apu2: coreboot + SeaBIOS, no UEFI. Legacy BIOS GRUB on the BIOS boot
  # partition declared in disko.nix.
  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.grub = {
    enable = true;
    device = diskById "ata-Samsung_SSD_850_EVO_mSATA_250GB_S33GNX0H807540M";
    efiSupport = false;
    # Render the grub menu on serial (the apu2 has no video output):
    extraConfig = ''
      serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
      terminal_input serial
      terminal_output serial
    '';
  };

  # Kernel + login prompt on ttyS0:
  boot.kernelParams = [ "console=ttyS0,115200n8" ];
  systemd.services."serial-getty@ttyS0".enable = true;

  clan-destiny.pihole-ftl.enable = true;

  clan-destiny.usergroups.createNormalUsers = familyUserNames;

  clan-destiny.nixpkgs.unfreePredicates = [ "cnijfilter2" ];

  clan-destiny.print-server = {
    enable = true;
    drivers = [ pkgs.cnijfilter2 ];
    interfaces = interfacesByRole.lan;
    serverAliases = [
      config.networking.fqdn
      "${config.networking.hostName}.local"
    ];
    windowsClients = {
      enable = true;
      workgroup = "CLAN-DESTINY";
      printers = [ "iP110" ];
    };
  };

  # Serial discovered via `lsusb` on the host. PPD name confirmed by building
  # cnijfilter2 6.90-1 and listing $out/share/cups/model.
  hardware.printers.ensurePrinters = [
    {
      name = "iP110";
      description = "Canon Pixma iP110";
      location = "SFO";
      deviceUri = "usb://Canon/iP110%20series?serial=16A623";
      model = "canonip110.ppd";
    }
  ];

  nix.settings = {
    substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
    trusted-substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
  };

  services.tailscale.enable = true;
}
