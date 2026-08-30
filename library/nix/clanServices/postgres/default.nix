# PostgreSQL fleet topology: every role `server` machine runs a PostgreSQL
# cluster with dump-based backups enabled, and the single `backups-receiver`
# machine receives every server's dumps into per-zone directories backed by
# dedicated ZFS datasets.
#
# Role membership is the single source of truth: holding the `server` role
# (assigned via the `postgres` inventory tag) enables the cluster module and
# its dump pipeline, and the backup job, the receiver's copy of it, and the
# receiver's per-zone dataset are all derived from it. Adding or moving a
# PostgreSQL instance is one inventory edit.
#
# Both roles compute the job set from the same static inputs, so the two ends
# always agree on the fields sshd-agent authorizes and pins against.
# Per-machine values (dump directory, hook programs) come from each machine's
# own `clan-destiny.postgresql.backup.*` options, whose defaults are
# fleet-wide constants (same package, same path on every host).
{ lib, ... }:
let
  backupsLib = import ../backups-lib.nix { inherit lib; };
  serviceName = "clan-destiny/postgres";

  # Evaluated in a participating machine's own NixOS eval; `config` is that
  # machine's config.
  mkInstanceJobs =
    {
      instanceName,
      roles,
      config,
      idFromHostname,
      zoneFromHostname,
    }:
    let
      receiver = backupsLib.receiverOf serviceName instanceName roles;
      pgBackupCfg = config.clan-destiny.postgresql.backup;
      mkJob =
        serverName:
        lib.nameValuePair "postgres_${idFromHostname serverName}_on_${idFromHostname receiver.name}" {
          type = "rsync";
          direction = "push";
          localHost = backupsLib.fqdnOf serverName;
          localPath = backupsLib.rsyncDir pgBackupCfg.dumpDir;
          remoteHost = receiver.fqdn;
          remoteEndpoint = receiver.settings.endpoint;
          remotePath = backupsLib.rsyncDir "${receiver.settings.baseDir}/${zoneFromHostname serverName}/postgres";
          preDumpCommand = pgBackupCfg.dumpHook;
          # Destructive (the restore hook replays a `pg_dumpall --clean`), so
          # it only ever runs on an explicit restore invocation, never on a
          # dump.
          postRestoreCommand = pgBackupCfg.restoreHook;
        };
    in
    lib.listToAttrs (map mkJob (lib.attrNames (roles.server.machines or { })));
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
    perInstance =
      { instanceName, roles, ... }:
      {
        nixosModule =
          {
            config,
            lib,
            self,
            ...
          }:
          {
            clan-destiny.postgresql.enable = lib.mkDefault true;
            clan-destiny.postgresql.backup.enable = lib.mkDefault true;

            # The role only sets defaults, so a machine module can still force
            # them off; that would silently back up stale or empty dumps, so
            # treat it as a configuration conflict instead.
            assertions = [
              {
                assertion = config.clan-destiny.postgresql.enable && config.clan-destiny.postgresql.backup.enable;
                message = ''
                  clan-destiny/postgres: this machine holds the server role but
                  clan-destiny.postgresql.enable or
                  clan-destiny.postgresql.backup.enable was overridden to
                  false; drop the override or remove the machine from the role
                  (the postgres inventory tag).
                '';
              }
            ];

            clan-destiny.backups.jobsByName = mkInstanceJobs {
              inherit instanceName roles config;
              inherit (self.inputs.destiny-core.lib) idFromHostname zoneFromHostname;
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
      {
        instanceName,
        roles,
        settings,
        ...
      }:
      {
        nixosModule =
          {
            config,
            lib,
            self,
            ...
          }:
          let
            inherit (self.inputs.destiny-core.lib) idFromHostname zoneFromHostname;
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
            clan-destiny.backups.jobsByName = mkInstanceJobs {
              inherit instanceName roles config;
              inherit idFromHostname zoneFromHostname;
            };

            clan-destiny.fsflip.zfs.datasets = lib.listToAttrs (map mkDataset zones);
          };
      };
  };
}
