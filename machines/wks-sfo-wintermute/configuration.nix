# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  self,
  ...
}:
let
  inherit (self.inputs) destiny-config;

  enableSecureBoot = false;

  familyUserNames = builtins.attrNames destiny-config.lib.usergroups.familyUsers;
in
{
  imports = [
    ./game-streaming.nix

    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
    self.nixosModules.gaming
  ];

  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = !enableSecureBoot;
  boot.lanzaboote.enable = enableSecureBoot;
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  clan-destiny = {
    ai-agents.ssh-ca.requester = {
      enable = true;
      user = "kal";
    };
    usergroups.createNormalUsers = familyUserNames;
    vault-client.enable = true;
    gaming = {
      enable = true;
      users = [ "kal" ];
    };
    gameStreaming = {
      enable = false;
      # Pin Sunshine's KMS capture to DP-1, the EDID-forced 2560x1600 output
      # (Sunshine log: `Monitor 1 is DP-1: LNX WQXGA_60`). The value is the monitor
      # *index* "1", not the connector name -- Sunshine parses output_name as an
      # integer. Without it capture defaults to monitor 0 (HDMI-A-1 / the PiKVM)
      # and the client only sees a cropped slice of the wrong output.
      outputName = "1";
    };
  };

  networking.hostId = "edc840e0";

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
