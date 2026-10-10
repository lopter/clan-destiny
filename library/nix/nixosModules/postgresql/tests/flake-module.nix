# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Registers the PostgreSQL NixOS VM checks. Add this file to the top-level
# `imports` list in @clan-destiny/flake.nix (alongside
# ./library/nix/packages/fly-io-pop/flake-module.nix).
{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        # Cluster bring-up + provisioning + full backup/restore round-trip
        # through the real cert-authenticated transport.
        postgresql-backup-restore = import ./postgresql-backup-restore.nix { inherit self pkgs; };
        # Major-version upgrade (17 -> 18) driving the shipped upgrade script.
        postgresql-major-upgrade = import ./postgresql-major-upgrade.nix { inherit self pkgs; };
      };
    };
}
