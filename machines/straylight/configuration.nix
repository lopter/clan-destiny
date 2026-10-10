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
    usergroups.createNormalUsers = [ "kal" ];
    vault-client.enable = true;
  };

  home-manager.users.kal.clan-destiny.fixedWidthFontSize = 14;

  networking.hostId = "e6659b30";

  services = {
    tailscale.enable = true;
  };
}
