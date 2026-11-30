# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  self,
  ...
}:
{
  imports = [
    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  clan-destiny = {
    ai-agents.ssh-ca.requester = {
      enable = true;
      user = "kal";
    };
    usergroups.createNormalUsers = [ "kal" ];
    vault-client.enable = true;
    # No `startPercent`: `macsmc-power` computes it as `stopPercent - 5`.
    batteryChargeLimit = {
      enable = true;
      stopPercent = 80;
    };
  };

  home-manager.users.kal.clan-destiny.fixedWidthFontSize = 14;

  networking.hostId = "e6659b30";

  services = {
    tailscale.enable = true;
  };
}
