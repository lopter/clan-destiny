# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        nginx-reload = import ./nginx-reload.nix { inherit self pkgs; };
        nginx-stale-master = import ./nginx-stale-master.nix { inherit self pkgs; };
      };
    };
}
