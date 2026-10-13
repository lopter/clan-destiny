# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# PostgreSQL fleet topology: every role `server` machine runs a PostgreSQL
# cluster with dump-based backups enabled, and the single `backups-receiver`
# machine receives every server's dumps into per-zone directories backed by
# dedicated ZFS datasets.
#
# Role membership is the single source of truth: holding the `server` role
# (assigned with the `postgres` inventory tag) enables the cluster module and
# its dump pipeline, and the backup job and the receiver's per-zone dataset are
# both derived from it. To add or move a PostgreSQL instance is one inventory
# edit.
#
# The service does NOT build the backup job rows. `flake.lib.backups.jobsByName`
# builds them once from this instance's resolved roles, and every machine in
# the fleet lists them. This service adds the two fields that a row cannot
# hold, because they are store paths that only resolve on the machine that runs
# the job: the dump hook and the restore hook. The `server` role adds them to
# its OWN row, in its own machine's evaluation.
{ self }:
{ lib, ... }:
let
  backupsLib = self.lib.backups;
  inherit (self.inputs.destiny-core.lib) idFromHostname zoneFromHostname;
  serviceName = "clan-destiny/postgres";

  # The row that `flake.lib.backups` builds for one server. Both sides compute
  # the name from the same two machine names, so the hooks land on the right
  # row.
  jobNameFor =
    serverName: receiverName: "postgres_${idFromHostname serverName}_on_${idFromHostname receiverName}";

  receiverNameOf =
    instanceName: roles:
    let
      names = lib.attrNames (roles.${backupsLib.receiverRoleName}.machines or { });
    in
    if names == [ ] then
      throw (
        "${serviceName} instance '${instanceName}': no ${backupsLib.receiverRoleName} "
        + "role machine; add roles.${backupsLib.receiverRoleName}.machines.<name> "
        + "to receive the backups."
      )
    else
      lib.head names;
in
{
  _class = "clan.service";
  manifest.name = serviceName;
  manifest.description = "PostgreSQL servers with central dump-based backups";
  manifest.readme = builtins.readFile ./README.md;
  manifest.categories = [ "System" ];

  manifest.constraints.roles.${backupsLib.receiverRoleName}.minMachines = 1;
  manifest.constraints.roles.${backupsLib.receiverRoleName}.maxMachines = 1;

  roles.server = {
    description = ''
      A machine running a PostgreSQL cluster whose dump directory is pushed
      to the instance's `backups-receiver` machine. Assign with the
      `postgres` inventory tag; holding the role enables
      `clan-destiny.postgresql` and its backup dumps.
    '';
    interface =
      { lib, ... }:
      {
        options.dumpDir = lib.mkOption {
          description = ''
            Directory where the pre-dump hook writes `pg_dumpall` output and
            which the rsync job ships. It is a role setting, not a machine
            option, because the job row that carries it is part of the table on
            every host: a machine option only holds the correct value on the
            machine that runs the cluster. The role module assigns it to
            `clan-destiny.postgresql.backups.dumpDir`, so there is one source
            of truth. To give one server a different directory, set
            `roles.server.machines.<name>.settings.dumpDir` in the inventory,
            never the machine's own configuration.

            The default keeps the dump off the cluster volume so that a large
            dump cannot exhaust the database's own free space.
          '';
          type = lib.types.nonEmptyStr;
          default = "/var/backups/postgresql";
        };
      };

    perInstance =
      {
        instanceName,
        roles,
        machine,
        settings,
        ...
      }:
      {
        nixosModule =
          { config, lib, ... }:
          let
            jobName = jobNameFor machine.name (receiverNameOf instanceName roles);
            pgBackupsCfg = config.clan-destiny.postgresql.backups;
          in
          {
            clan-destiny.postgresql.enable = lib.mkDefault true;
            clan-destiny.postgresql.backups.dumpDir = settings.dumpDir;

            assertions = [
              # The role only sets a default for `enable`, so a machine module
              # can still force it off; that would back up stale or empty dumps
              # without a word, so treat it as a configuration conflict.
              {
                assertion = config.clan-destiny.postgresql.enable;
                message = ''
                  clan-destiny/postgres: this machine holds the server role but
                  clan-destiny.postgresql.enable was overridden to false; drop
                  the override or remove the machine from the role (the
                  postgres inventory tag).
                '';
              }
              # The hooks below attach to a row that `flake.lib.backups` must
              # have built. If the two names disagree, the hooks would create a
              # row with no `type`, and the module system would report a missing
              # option instead of the real cause.
              {
                assertion = config.clan-destiny.backups.jobsByName ? ${jobName};
                message = ''
                  clan-destiny/postgres: job '${jobName}' is not in the
                  fleet-wide job table; flake.lib.backups.jobsByName must build
                  a row for instance '${instanceName}' under this name.
                '';
              }
            ];

            # Sender-only fields. They are store paths, so only this machine may
            # define them: a row is rendered on every host, and a host must not
            # depend on the packages of a workload it does not run. The restore
            # hook replays a `pg_dumpall --clean`, so it is destructive and only
            # ever runs on an explicit restore, never on a dump.
            clan-destiny.backups.jobsByName.${jobName} = {
              preDumpCommand = pgBackupsCfg.dumpHook;
              postRestoreCommand = pgBackupsCfg.restoreHook;
            };
          };
      };
  };

  roles.${backupsLib.receiverRoleName} = {
    description = ''
      The machine receiving every server's dumps, one directory per zone,
      each backed by its own ZFS dataset.
    '';
    interface =
      { lib, ... }:
      {
        options = {
          endpoint = backupsLib.endpointOption;
          baseDir = lib.mkOption {
            description = ''
              Directory under which the per-zone dump directories live
              (`<baseDir>/<zone>/postgres`).
            '';
            type = lib.types.nonEmptyStr;
          };
          pool = lib.mkOption {
            description = "ZFS pool holding the per-zone backup datasets.";
            type = lib.types.nonEmptyStr;
          };
        };
      };

    perInstance =
      { roles, settings, ... }:
      {
        nixosModule =
          { lib, ... }:
          let
            zones = lib.unique (map zoneFromHostname (lib.attrNames (roles.server.machines or { })));
            mkDataset =
              zone:
              lib.nameValuePair "${settings.pool}/backups/by-zone/${zone}/postgres" {
                mountpoint = "${settings.baseDir}/${zone}/postgres";
                options = {
                  recordsize = "1M";
                  compression = "zstd";
                  atime = "off";
                  "com.sun:auto-snapshot" = "true";
                  "com.sun:auto-snapshot:frequent" = "false";
                  "com.sun:auto-snapshot:hourly" = "false";
                };
              };
          in
          {
            # The receiver adds no job fields. It holds the inbound rows because
            # every host holds every row, and `sshd-agent` reads only the fields
            # that `flake.lib.backups` already built.
            clan-destiny.fsflip.zfs.datasets = lib.listToAttrs (map mkDataset zones);
          };
      };
  };
}
