# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Cluster + provisioning + full backup/restore round-trip through the real
# cert-authenticated clan-destiny-backups transport, reusing the destiny-core
# SSH-CA harness. siteA runs the cluster and owns the job; siteB is the
# backups receiver. The restore path is exercised end-to-end via the tool:
# `restore` pulls the dump back from siteB and replays it through the module's
# restoreHook (postRestoreCommand).
{ self, pkgs }:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (self.inputs) destiny-core;

  # Rsync-only transport here, so the zfs-free build keeps the node lean (matches
  # how the harness's own rsync check builds it)).
  backups = destiny-core.packages.${system}.backups.override { useZfs = false; };

  # Build the hooks package directly (the `jobs` seam is evaluated before the
  # nodes, so it cannot read node config). This is the exact artifact the module
  # ships; reference the binaries under bin/, not the package dir.
  hooks = self.packages.${system}.postgresql-backups-hooks.override {
    postgresql = pkgs.postgresql_18;
  };

  dumpDir = "/var/backup/postgresql";
  receiverDir = "/srv/pg-backups";
  dataDir = "/stash/volumes/postgres/18";
in
pkgs.testers.runNixOSTest (
  destiny-core.lib.backups.mkSshTransportTest {
    inherit pkgs backups;
    name = "postgresql-backup-restore";

    # siteA = the DB host (localHost); siteB = the backups receiver.
    jobs = {
      pg-dump = {
        type = "rsync";
        direction = "push";
        localHost = "siteA";
        # Trailing slash: rsync mirrors the *contents* of the dump dir (all.sql)
        # into remotePath, rather than nesting it under a `postgresql/` subdir.
        # The tool passes localPath verbatim, so the slash is the job's job.
        localPath = "${dumpDir}/";
        remoteHost = "siteB";
        remotePath = "${receiverDir}/";
        preDumpCommand = "${hooks}/bin/clan-destiny-postgresql-dump";
        postRestoreCommand = "${hooks}/bin/clan-destiny-postgresql-restore";
      };
    };

    siteModule =
      nodeName:
      if nodeName == "siteA" then
        {
          # fsflip is imported so `clan-destiny.fsflip` (referenced by the
          # postgresql module's zfs storage branch, even under mkIf) is a
          # declared option; it stays inert here (no datasets, storage = "none").
          imports = [
            self.nixosModules.postgresql
            self.nixosModules.fsflip
          ];
          clan-destiny.postgresql = {
            enable = true;
            storage.manage = "none";
            backups.dumpDir = dumpDir;
            databases = [ { name = "app"; } ];
          };
          users.users.app = {
            isSystemUser = true;
            group = "app";
          };
          users.groups.app = { };
          # The dump dir must exist at dump time; the hook (run as postgres)
          # writes all.sql here.
          systemd.tmpfiles.rules = [ "d ${dumpDir} 0700 postgres postgres - -" ];
        }
      else
        {
          # The receiver just stores the shipped dump.
          environment.systemPackages = [ pkgs.rsync ];
          systemd.tmpfiles.rules = [ "d ${receiverDir} 0755 root root - -" ];
        };

    # Appended after the harness bring-up (which has already called start_all()
    # and deployed /etc/clan-destiny-backups.json to both sites).
    testScript = # python
      ''
        siteA.wait_for_unit("postgresql.service")
        siteA.wait_for_unit("postgresql-setup.service")

        with subtest("cluster: version subdir, socket-only, checksums, DB ownership"):
            siteA.succeed("test -f ${dataDir}/PG_VERSION")
            siteA.fail("psql -h 127.0.0.1 -U postgres -c 'SELECT 1' 2>/dev/null")
            assert "on" in siteA.succeed(
                "runuser -u postgres -- psql -tAc 'SHOW data_checksums'")
            owner = siteA.succeed(
                "runuser -u postgres -- psql -tAc "
                "\"SELECT pg_catalog.pg_get_userbyid(datdba) FROM pg_database WHERE datname='app'\""
            ).strip()
            assert owner == "app", owner

        with subtest("seed data (peer login as the app system user)"):
            siteA.succeed(
                "runuser -u app -- psql app -c "
                "'CREATE TABLE t (id int primary key, v text); "
                "INSERT INTO t VALUES (1, $$alpha$$), (2, $$beta$$)'")

        with subtest("dump ships to siteB over the cert-authenticated rsync path"):
            siteA.succeed("clan-destiny-backups dump --job pg-dump 2>&1")
            siteB.succeed("test -s ${receiverDir}/all.sql")

        with subtest("catastrophic loss (rm the whole cluster) + tool-driven restore"):
            # Nuke the entire data directory (simulate a lost disk), then let
            # provisioning re-create the empty volume and the module re-initdb a
            # fresh, empty cluster on restart.
            siteA.succeed("systemctl stop postgresql.service")
            siteA.succeed("rm -rf /stash/volumes/postgres/18")
            siteA.succeed("install -d -o postgres -g postgres -m 0700 /stash/volumes/postgres/18")
            siteA.succeed("systemctl start postgresql.service")
            siteA.wait_for_unit("postgresql.service")
            siteA.wait_for_unit("postgresql-setup.service")
            # the fresh cluster's app db is empty — table t is gone:
            siteA.fail("runuser -u app -- psql -tAc 'SELECT 1 FROM t' app 2>/dev/null")
            # restore: pull the dump back from siteB and replay via postRestoreCommand
            siteA.succeed("clan-destiny-backups restore --job pg-dump 2>&1")
            rows = siteA.succeed(
                "runuser -u app -- psql -tAc 'SELECT count(*) FROM t' app").strip()
            assert rows == "2", rows
      '';
  }
)
