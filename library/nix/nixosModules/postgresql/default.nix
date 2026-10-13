# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  cfg = config.clan-destiny.postgresql;

  # psqlSchema is the on-disk cluster format id == the major version string
  # ("18"). It namespaces the data directory so old/new clusters coexist for
  # pg_upgrade.
  psqlSchema = cfg.package.psqlSchema;

  hooks = self.packages.${system}.postgresql-backups-hooks.override {
    postgresql = cfg.package;
  };
  dumpHookBin = "${hooks}/bin/clan-destiny-postgresql-dump";
  restoreHookBin = "${hooks}/bin/clan-destiny-postgresql-restore";

  mkUpgrade =
    old:
    let
      oldPg = old.withPackages cfg.extensions;
      newPg = cfg.package.withPackages cfg.extensions;
    in
    pkgs.writeShellApplication {
      name = "upgrade-pg-cluster-${old.psqlSchema}-to-${psqlSchema}";
      runtimeInputs = with pkgs; [
        bash
        util-linux
        coreutils
        gnugrep
        systemd
      ];
      text = ''
        exec ${./upgrade-pg-cluster.bash} \
          --old-datadir ${lib.escapeShellArg "${toString cfg.dataDirBase}/${old.psqlSchema}"} \
          --new-datadir ${lib.escapeShellArg "${toString cfg.dataDirBase}/${psqlSchema}"} \
          --old-bindir ${lib.escapeShellArg "${oldPg}/bin"} \
          --new-bindir ${lib.escapeShellArg "${newPg}/bin"} \
          "$@"
      '';
    };
in
{
  options.clan-destiny.postgresql = {
    enable = lib.mkEnableOption "the clan-destiny PostgreSQL cluster";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.postgresql_18;
      defaultText = lib.literalExpression "pkgs.postgresql_18";
      description = ''
        The PostgreSQL server package. Pinned explicitly rather than left to the
        `system.stateVersion`-derived default (which only selects 18 at
        `stateVersion >= 26.11`).
      '';
    };

    extensions = lib.mkOption {
      type = lib.types.functionTo (lib.types.listOf lib.types.package);
      default = _ps: [ ];
      defaultText = lib.literalExpression "ps: [ ]";
      example = lib.literalExpression "ps: [ ps.vectorchord ps.pgvector ]";
      description = ''
        Cluster-wide extensions, passed to `services.postgresql.extensions` and
        reused when building the pg_upgrade scripts so the old and new servers
        carry the same shared libraries. Consumers may add their own extensions
        through the ordinary `services.postgresql.extensions` merge.
      '';
    };

    dataDirBase = lib.mkOption {
      type = lib.types.path;
      default = "/stash/volumes/postgres";
      description = "The tuned volume root; the cluster lives in a per-major subdir underneath it.";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      default = "${cfg.dataDirBase}/${psqlSchema}";
      defaultText = lib.literalExpression ''"''${dataDirBase}/''${package.psqlSchema}"'';
      description = ''
        The cluster data directory, version-namespaced under `dataDirBase`. The
        version subdir is what lets a major upgrade keep the old and new
        clusters side by side.
      '';
    };

    storage = {
      manage = lib.mkOption {
        type = lib.types.enum [
          "zfs"
          "btrfs-subvolume"
          "none"
        ];
        default = "none";
        description = ''
          How the module provisions `dataDirBase`:
          - `zfs`: emit an fsflip dataset (live-safe) + fix ownership. Requires
            `storage.zfsDataset`.
          - `btrfs-subvolume`: create a btrfs subvolume via tmpfiles and set
            `nodatacow` (chattr +C) while it is still empty.
          - `none`: only fix ownership; the path is provided externally.
        '';
      };

      zfsDataset = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "ashpool-system/volumes/postgres";
        description = ''
          The fully-qualified `<pool>/<dataset>` name for the fsflip-managed
          data volume. Required when `storage.manage == "zfs"`.
        '';
      };
    };

    databases = lib.mkOption {
      default = [ ];
      description = ''
        Databases to provision for services that do NOT self-provision (e.g.
        grafana). Each becomes an `ensureDatabases` + `ensureUsers` pair with
        `ensureDBOwnership` and peer-auth login. Services that self-provision
        (immich, paperless-ngx, niks3) drive `services.postgresql.ensure*`
        themselves and must NOT be listed here.
      '';
      type = lib.types.listOf (
        lib.types.submodule (
          { config, ... }:
          {
            options = {
              name = lib.mkOption {
                type = lib.types.nonEmptyStr;
                description = "Database name (and, by the peer-auth invariant, the owning role and system user).";
              };
              owner = lib.mkOption {
                type = lib.types.nonEmptyStr;
                default = config.name;
                defaultText = lib.literalExpression "name";
                description = ''
                  Owning role. Must equal `name` (peer auth logs in as the
                  same-named system user, and `ensureDBOwnership` requires the
                  role name to match the database name).
                '';
              };
            };
          }
        )
      );
    };

    settings = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.oneOf [
          lib.types.bool
          lib.types.int
          lib.types.float
          lib.types.str
        ]
      );
      default = { };
      description = "Extra postgresql.conf settings, merged into `services.postgresql.settings`.";
    };

    backups = {
      dumpDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/backups/postgresql";
        description = ''
          Where the pre-dump hook writes `pg_dumpall` output and what the rsync
          job ships. Kept off the cluster volume by default so a large dump
          cannot exhaust the database's own free space.

          The type, the default and this description are kept for standalone
          use (a machine that enables `clan-destiny.postgresql` with no clan
          service, as the NixOS VM test does). Under the
          clan-destiny/postgres service the `server` role assigns this option
          from `roles.server.settings.dumpDir`, which is also what
          `flake.lib.backups.jobsByName` reads to build the job's `localPath`,
          so move the directory through the inventory setting and not here.
        '';
      };

      dumpHook = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = dumpHookBin;
        defaultText = lib.literalExpression ''"''${hooks}/bin/clan-destiny-postgresql-dump"'';
        description = ''
          Absolute path to the `clan-destiny-backups` pre-dump hook binary (runs
          `pg_dumpall` as the postgres superuser over the unix socket into
          `localPath`). A path to the executable *file*, not the package dir, as
          the backups job's `preDumpCommand` requires. Exposed with a default
          (not set inside `config`) so it resolves even on a host where
          `enable = false`; the clan-destiny/postgres service reads it in the
          `server` role only, never on the backups receiver, because a store
          path in a job row would drag the PostgreSQL package into the closure
          of every machine that holds the row.
        '';
      };

      restoreHook = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = restoreHookBin;
        defaultText = lib.literalExpression ''"''${hooks}/bin/clan-destiny-postgresql-restore"'';
        description = ''
          Absolute path to the `clan-destiny-backups` post-restore hook binary
          (replays `localPath/all.sql` via psql). Destructive (the dump is
          `--clean --if-exists`), so it only runs when a restore job explicitly
          wires it as `postRestoreCommand`.
        '';
      };
    };

    migration.fromPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression "[ pkgs.postgresql_17 ]";
      description = ''
        Older major packages to build `upgrade-pg-cluster` scripts against.
        Empty keeps the extra postgres closures out of the system; a non-empty
        list realizes both majors and puts the upgrade script(s) on PATH. The
        transfer mode is always `--clone` (reflink/block-clone), which is correct
        because both clusters share one filesystem.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.storage.manage != "zfs" || cfg.storage.zfsDataset != null;
            message = "clan-destiny.postgresql: storage.manage = \"zfs\" requires storage.zfsDataset to be set.";
          }
          {
            assertion = lib.all (d: d.owner == d.name) cfg.databases;
            message = ''
              clan-destiny.postgresql: every databases[].owner must equal its
              name (peer auth logs in as the same-named system user and
              ensureDBOwnership requires role name == database name).
            '';
          }
        ];

        services.postgresql = {
          enable = true;
          package = cfg.package;
          dataDir = cfg.dataDir;
          extensions = cfg.extensions;

          ensureDatabases = map (d: d.name) cfg.databases;
          ensureUsers = lib.flip map cfg.databases (d: {
            name = d.owner;
            ensureDBOwnership = true;
          });

          # Socket-only: every consumer uses the unix socket with peer auth, so
          # no TCP listener and no TLS. The upstream module sets
          # `listen_addresses = "localhost"` at normal priority (postgresql.nix:643),
          # so mkForce is required to override it to "" — a plain "" would conflict
          # and mkDefault would lose, leaving a localhost TCP listener.
          settings = {
            listen_addresses = lib.mkForce "";
            shared_preload_libraries = [ "pg_stat_statements" ];
          }
          // cfg.settings;
        };

        # A non-default dataDir gets ReadWritePaths (not StateDirectory) from the
        # upstream module (postgresql.nix:843-846). ReadWritePaths does NOT create
        # the path, and systemd fails to set up the service mount namespace if it
        # is missing — so, unlike the default StateDirectory path, we must create
        # the versioned dataDir ourselves (empty + postgres-owned; initdb then
        # populates it). The storage branches below create dataDirBase; this rule
        # creates the per-major subdir under it. tmpfiles orders parents first, so
        # this runs after whichever branch provisions dataDirBase.
        systemd.tmpfiles.rules = [
          "d ${cfg.dataDir} 0700 postgres postgres - -"
          "d ${cfg.backups.dumpDir} 0700 postgres postgres - -"
        ];

        # Order postgres after tmpfiles so the btrfs subvolume + nodatacow
        # attribute (and the dataDir above) are in place before initdb first
        # writes (harmless on ZFS).
        systemd.services.postgresql.after = [ "systemd-tmpfiles-setup.service" ];
      }

      (lib.mkIf (cfg.storage.manage == "zfs") {
        clan-destiny.fsflip.zfs.datasets.${cfg.storage.zfsDataset} = {
          mountpoint = toString cfg.dataDirBase;
          options = {
            recordsize = "16K";
            atime = "off";
            compression = "zstd";
            "com.sun:auto-snapshot" = "false";
            logbias = "latency";
          };
        };
        # fsflip mounts the dataset before local-fs.target; fix ownership on it.
        systemd.tmpfiles.rules = [
          "d ${cfg.dataDirBase} 0700 postgres postgres - -"
        ];
      })

      (lib.mkIf (cfg.storage.manage == "btrfs-subvolume") {
        systemd.tmpfiles.rules = [
          # parent dir must exist for the v/h rules below
          "d ${dirOf cfg.dataDirBase} 0755 root root - -"
          # create the btrfs subvolume owned by postgres...
          "v ${cfg.dataDirBase} 0700 postgres postgres - -"
          # ...and set nodatacow while it is still empty, so initdb's files
          # inherit No_COW (chattr +C only affects files created afterwards).
          "h ${cfg.dataDirBase} - - - - +C"
        ];
      })

      (lib.mkIf (cfg.storage.manage == "none") {
        systemd.tmpfiles.rules = [
          "d ${cfg.dataDirBase} 0700 postgres postgres - -"
        ];
      })

      (lib.mkIf (cfg.migration.fromPackages != [ ]) {
        environment.systemPackages = map mkUpgrade cfg.migration.fromPackages;
      })
    ]
  );
}
