# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  writeShellApplication,
  symlinkJoin,
  postgresql,
  util-linux,
  gnused,
}:
let
  runtimeInputs = [
    postgresql # pg_dumpall / psql
    util-linux # runuser
    gnused # sed (restore: strip the bootstrap-role statements)
  ];

  # pg_dumpall the whole cluster (roles + every database) as the postgres
  # superuser over the unix socket (peer auth), into the directory the tool
  # exports as CLAN_DESTINY_BACKUPS_LOCAL_PATH (= the job's localPath). Prints
  # nothing on stdout, so the tool ships localPath as-is.
  dump = writeShellApplication {
    name = "clan-destiny-postgresql-dump";
    inherit runtimeInputs;
    text = ''
      umask 0077
      out="''${CLAN_DESTINY_BACKUPS_LOCAL_PATH:?dump dir (localPath) not set by the backups tool}"
      # --clean --if-exists makes the dump self-contained for a clean restore.
      runuser -u postgres -- pg_dumpall --clean --if-exists --file="$out/all.sql"
    '';
  };

  # Replay the pulled-back dump into the running cluster. DESTRUCTIVE:
  # pg_dumpall --clean drops and recreates roles/databases, so this only ever
  # runs on an explicit `restore` (never on a dump). Real DR: DROP DATABASE fails
  # while a consumer still holds a connection — stop the consuming services
  # before a real restore. A freshly-initdb'd cluster (full-loss DR) has no such
  # connections, so this replays cleanly there.
  #
  # `pg_dumpall --clean` also emits self-referential statements for the bootstrap
  # superuser: `DROP ROLE IF EXISTS postgres;` and `CREATE ROLE postgres;`.
  # Replayed AS postgres these are impossible ("current user cannot be dropped" /
  # "role postgres already exists") and, under ON_ERROR_STOP, abort the entire
  # restore before any data is loaded. Strip exactly those two lines (sed runs as
  # root and reads the dump; the pipe feeds psql on stdin). Everything else — the
  # `ALTER ROLE postgres WITH …` that restores the superuser's attributes, and
  # every user role/database/table — still runs under ON_ERROR_STOP, so a genuine
  # failure is fatal and surfaced to the backups tool. `set -o pipefail` (from
  # writeShellApplication) propagates a psql failure through the pipe.
  restore = writeShellApplication {
    name = "clan-destiny-postgresql-restore";
    inherit runtimeInputs;
    text = ''
      umask 0077
      in_="''${CLAN_DESTINY_BACKUPS_LOCAL_PATH:?restore dir (localPath) not set by the backups tool}"
      sed -E '/^(DROP ROLE( IF EXISTS)?|CREATE ROLE) postgres;$/d' "$in_/all.sql" \
        | runuser -u postgres -- psql --set ON_ERROR_STOP=on postgres
    '';
  };
in
symlinkJoin {
  name = "postgresql-backups-hooks";
  paths = [
    dump
    restore
  ];
}
