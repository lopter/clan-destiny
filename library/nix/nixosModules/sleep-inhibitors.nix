# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The polkit grant that lets the members of a group take a logind block
# inhibitor on sleep.
#
# A system service has no login session, so polkit applies `allow_any` to it.
# That default asks for interactive authentication, and `systemd-inhibit`
# then fails with an authentication error. A unit that runs as root needs no
# grant, because polkit does not apply to uid 0.
{ config, lib, ... }:
let
  cfg = config.clan-destiny.sleep-inhibitors;

  inhibitBlockSleep = "org.freedesktop.login1.inhibit-block-sleep";
in
{
  options.clan-destiny.sleep-inhibitors = {
    enable = lib.mkEnableOption ''
      the polkit grant that lets the members of the `sleep-inhibitors` group
      take a block inhibitor on sleep
    '';
    group = lib.mkOption {
      description = "The group that the grant is for.";
      type = lib.types.nonEmptyStr;
      default = "sleep-inhibitors";
    };
  };

  config = lib.mkIf cfg.enable {
    # NixOS does not create a group from `extraGroups` alone. Without this
    # declaration, `isInGroup` never matches.
    users.groups.${cfg.group}.gid =
      lib.mkForce
        config.lib.clan-destiny.usergroups.groups.${cfg.group}.gid;

    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "${inhibitBlockSleep}" &&
            subject.isInGroup("${cfg.group}")) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
