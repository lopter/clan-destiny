# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, ... }:
let
  inherit (config.lib.clan-destiny) usergroups;

  familyUserNames = builtins.attrNames usergroups.familyUsers;
in
{
  clan-destiny = {
    ai-agents.ssh-ca.host.enable = true;
    typed-tags.interfacesByRole = {
      lan = [ "end0" ];
      tailnet-lopter-github = [ config.services.tailscale.interfaceName ];
    };
    usergroups.createNormalUsers = familyUserNames;
  };

  services.tailscale.enable = true;
}
