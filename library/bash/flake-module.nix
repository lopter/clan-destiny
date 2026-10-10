# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.syncthing-init-ignore-service = pkgs.writeShellApplication {
        name = "syncthing-init-ignore-service";
        text = builtins.readFile ./syncthing-init-ignore-service;
        runtimeInputs = [ pkgs.coreutils ];
      };
      packages.syncthing-init-remove-default-folder = pkgs.writeShellApplication {
        name = "syncthing-init-remove-default-folder";
        text = builtins.readFile ./syncthing-init-remove-default-folder;
        runtimeInputs = with pkgs; [ libxml2 curl ];
      };
      packages.postgresql-backups-hooks = pkgs.callPackage ./postgresql-backups-hooks/package.nix { };
    };
}
