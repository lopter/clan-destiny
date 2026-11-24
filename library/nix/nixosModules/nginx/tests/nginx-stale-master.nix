# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Start nginx with the upstream unit, then switch to a configuration with the
# nginx module. The master of the upstream unit cannot change its binary and
# does not read the config of the module: check that the reload fails without
# a signal to nginx, that nginx keeps serving requests, and that a switch to
# another nginx package upgrades nginx once nginx.service was restarted.
{ self, pkgs }:
let
  oldNginx = pkgs.nginxStable;
  newNginx = pkgs.nginxMainline;

  curl = "${pkgs.curl}/bin/curl";
in
pkgs.testers.runNixOSTest {
  name = "nginx-stale-master";

  nodes.machine =
    { lib, ... }:
    let
      migrated = {
        clan-destiny.nginx.enable = true;
      };
    in
    {
      imports = [
        self.nixosModules.nginx
        ./stubs.nix
      ];

      config = {
        services.nginx = {
          enable = true;
          package = oldNginx;
          virtualHosts.localhost = {
            default = true;
            locations."= /".return = "200 ok";
          };
        };

        specialisation.migrated.configuration = migrated;
        specialisation.migrated-upgraded.configuration = {
          imports = [ migrated ];
          services.nginx.package = lib.mkForce newNginx;
        };
      };
    };

  testScript =
    { nodes, ... }:
    let
      specialisations = "${nodes.machine.system.build.toplevel}/specialisation";
      switchToMigrated = "${specialisations}/migrated/bin/switch-to-configuration test";
      switchToMigratedUpgraded = "${specialisations}/migrated-upgraded/bin/switch-to-configuration test";
    in
    # python
    ''
      def unit_property(unit, name):
          return machine.succeed(
              f"systemctl show --property={name} --value {unit}"
          ).strip()

      def master_exe(pid):
          return machine.succeed(f"readlink /proc/{pid}/exe").strip()

      def curl_ok():
          machine.succeed(
              "${curl} --silent --fail http://127.0.0.1/ | grep --line-regexp ok"
          )

      machine.start()
      machine.wait_for_unit("nginx.service")
      machine.wait_for_open_port(80)
      stale_pid = unit_property("nginx.service", "MainPID")

      with subtest("the reload fails on the master of the upstream unit"):
          machine.fail("${switchToMigrated}")
          machine.succeed(
              "journalctl --unit nginx.service "
              f"--grep 'master process {stale_pid} was not started as "
              "`/etc/nginx/bin/nginx -c /etc/nginx/nginx-daemon.conf`'"
          )
          assert unit_property("nginx.service", "ReloadResult") != "success"

      with subtest("nginx was not signaled and serves requests"):
          machine.fail(
              "journalctl --unit nginx.service --grep 'signal .* received'"
          )
          assert unit_property("nginx.service", "ActiveState") == "active"
          assert unit_property("nginx.service", "MainPID") == stale_pid
          curl_ok()

      with subtest("a restart starts nginx from the stable path"):
          machine.succeed("systemctl restart nginx.service")
          machine.wait_for_open_port(80)
          old_pid = unit_property("nginx.service", "MainPID")
          assert old_pid != stale_pid, f"master process is still {stale_pid}"
          machine.succeed(f"grep --text /etc/nginx/bin/nginx /proc/{old_pid}/cmdline")
          curl_ok()

      with subtest("the switch to the new package upgrades nginx"):
          machine.succeed("${switchToMigratedUpgraded}")
          new_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert new_pid != old_pid, f"master process is still {old_pid}"
          assert master_exe(new_pid) == "${newNginx}/bin/nginx", master_exe(new_pid)
          assert unit_property("nginx.service", "ReloadResult") == "success"
          assert unit_property("nginx.service", "NRestarts") == "0"
          curl_ok()
    '';
}
