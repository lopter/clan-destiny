# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Test major-version upgrade (17 -> 18) on a ZFS node, driving the
# module-shipped `upgrade-pg-cluster` script so the migration runbook can be
# CI-validated. ZFS node so `--clone` (block cloning) is exercised as in
# production; 17 -> 18 so the checksum-mismatch reconciliation is covered (17
# defaults checksums off, 18 defaults them on).
{ self, pkgs }:
let
  pg17 = pkgs.postgresql_17;
  pg18 = pkgs.postgresql_18;
in
pkgs.testers.runNixOSTest {
  name = "postgresql-major-upgrade";

  nodes.machine =
    { lib, ... }:
    {
      # fsflip is imported so `clan-destiny.fsflip` (referenced by the postgresql
      # module's zfs storage branch, even under mkIf) is a declared option; it
      # stays inert here (no datasets, storage = "none").
      imports = [
        self.nixosModules.postgresql
        self.nixosModules.fsflip
      ];

      virtualisation.emptyDiskImages = [ 4096 ]; # -> /dev/vdb
      networking.hostId = "deadbeef";
      boot.supportedFilesystems = [ "zfs" ];
      environment.systemPackages = [ pkgs.zfs ]; # zpool/zfs; do NOT add a postgres pkg (collides with the service's finalPackage on PATH)

      clan-destiny.postgresql = {
        enable = true;
        package = pg18;
        storage.manage = "none"; # the test builds the ZFS dataset imperatively
        migration.fromPackages = [ pg17 ]; # realizes the 17->18 upgrade script (always --clone) on PATH
      };

      # Do NOT auto-start: the test creates the 17 cluster and upgrades it, then
      # starts the service on the upgraded /18 dir. Auto-start would initdb an
      # empty /18 first and defeat the test. The upstream postgresql.target is
      # wantedBy multi-user.target and Requires postgresql.service, so disabling
      # only the service's wantedBy is not enough — neutralise the target too.
      systemd.services.postgresql.wantedBy = lib.mkForce [ ];
      systemd.targets.postgresql.wantedBy = lib.mkForce [ ];
    };

  testScript = # python
    ''
      machine.start()
      machine.wait_for_unit("multi-user.target")

      with subtest("[zfs] tuned dataset mounted at the cluster volume"):
          machine.succeed("zpool create -f postgres /dev/vdb")
          machine.succeed(
              "zfs create -o recordsize=16K -o atime=off "
              "-o mountpoint=/stash/volumes/postgres postgres/data")
          machine.succeed(
              "chown postgres:postgres /stash/volumes/postgres && "
              "chmod 0700 /stash/volumes/postgres")

      with subtest("[17] create & seed the old cluster (checksums off, pre-18 reality)"):
          machine.succeed("install -d -o postgres -g postgres -m 0700 /stash/volumes/postgres/17")
          # PG17 initdb has no --no-data-checksums flag (that is PG18+); 17 defaults
          # to checksums OFF, which is exactly the pre-18 reality this test wants.
          machine.succeed(
              "runuser -u postgres -- ${pg17}/bin/initdb -D /stash/volumes/postgres/17 "
              "--encoding=UTF8 --locale=C")
          machine.succeed(
              "runuser -u postgres -- ${pg17}/bin/pg_ctl -D /stash/volumes/postgres/17 "
              "-o '-k /tmp -c listen_addresses=' -l /tmp/pg17.log -w start")
          machine.succeed(
              "runuser -u postgres -- ${pg17}/bin/psql -h /tmp postgres -c "
              "'CREATE EXTENSION pg_trgm; "
              "CREATE TABLE t (id int primary key, v text); "
              "INSERT INTO t VALUES (1, $$x$$), (2, $$y$$), (3, $$z$$)'")
          machine.succeed(
              "runuser -u postgres -- ${pg17}/bin/pg_ctl -D /stash/volumes/postgres/17 -w stop")

      with subtest("[upgrade] run the shipped upgrade-pg-cluster script (--clone)"):
          machine.succeed("upgrade-pg-cluster-17-to-18")
          machine.succeed("test -f /stash/volumes/postgres/18/PG_VERSION")

      with subtest("[18] start the module service on the upgraded cluster and verify"):
          machine.succeed("systemctl start postgresql.service")
          machine.wait_for_unit("postgresql.service")
          # The driver reconciles the new cluster's checksum state to the OLD
          # cluster's so pg_upgrade does not abort: 17 was checksums-off, so the
          # upgraded 18 cluster is off too. (This is the mismatch-reconciliation
          # path; clusters born at 18 are checksums-on in production.)
          assert "off" in machine.succeed(
              "runuser -u postgres -- psql -tAc 'SHOW data_checksums'")
          rows = machine.succeed(
              "runuser -u postgres -- psql -tAc 'SELECT count(*) FROM t' postgres").strip()
          assert rows == "3", rows
          assert "pg_trgm" in machine.succeed(
              "runuser -u postgres -- psql -tAc "
              "\"SELECT extname FROM pg_extension\" postgres")

      with subtest("[rollback] the old 17 cluster is left intact under --clone"):
          machine.succeed("test -f /stash/volumes/postgres/17/PG_VERSION")
    '';
}
