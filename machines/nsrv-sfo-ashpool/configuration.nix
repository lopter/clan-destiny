# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, ... }:
let
  inherit (config.lib.clan-destiny) usergroups;

  familyUserNames = builtins.attrNames usergroups.familyUsers;
in
{
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostId = "78410b1c";

  clan-destiny = {
    acl-watcher.enable = false; # TODO: see why it does not work
    certbot-vault.enable = true;
    nginx.nixos-proxy-cache.enable = true;
    # niks3 (downstream) self-provisions its own database; do not list it here.
    # postgresql.enable comes from the postgres server role (the postgres
    # inventory tag in clan.nix).
    postgresql = {
      storage = {
        manage = "zfs";
        zfsDataset = "ashpool-system/volumes/postgres";
      };
    };
    starrs-gate.enable = false;
    syncthing = {
      createUserSystemInstances = [
        "kal"
      ];
      containerHostnameSuffix = "ashpool";
    };
    usergroups.createNormalUsers = familyUserNames;
    vault-server = {
      enable = true;
      nodeId = "sfo1";
    };
    vault-client.enable = true;
    vault-snapshooter.enable = true;
  };

  services = {
    gitolite.enable = true;
    mpd.enable = true;
    tailscale.enable = true;
  };

  networking.useDHCP = true;
}
