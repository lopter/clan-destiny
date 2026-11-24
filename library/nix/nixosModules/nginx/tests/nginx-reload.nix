# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Switch to a configuration with a different nginx package while clients send
# requests, and check that nginx.service is not restarted, that no request
# fails, that a slow download started before the switch completes, and that a
# config change while the old master finishes that download reaches the new
# master. Also check that a config change reloads nginx, that a switch to a
# corrected config after a failed reload reloads nginx, that a stop finishes
# the requests in flight, that nginx restarts when a master dies, that the
# master of an upgrade upgrades again, and that systemd does not read the PID
# file before nginx writes it.
{ self, pkgs }:
let
  oldNginx = pkgs.nginxStable;
  newNginx = pkgs.nginxMainline;

  slowFileSize = 4 * 1024 * 1024;
  slowRate = "256k"; # 16s for slowFileSize, less than worker_shutdown_timeout
  restartTimeoutSec = 10;

  webRoot = pkgs.runCommand "nginx-reload-www" { } ''
    mkdir "$out"
    echo ok > "$out/index.html"
    head --bytes=${toString slowFileSize} /dev/zero > "$out/slow"
  '';

  curl = "${pkgs.curl}/bin/curl";
  bash = "${pkgs.bash}/bin/bash";
  sleep = "${pkgs.coreutils}/bin/sleep";
in
pkgs.testers.runNixOSTest {
  name = "nginx-reload";

  nodes.machine =
    { lib, ... }:
    let
      reconfigured = {
        services.nginx.virtualHosts.localhost.locations."= /reconfigured".return = "200 reconfigured";
      };
      upgraded = {
        services.nginx.package = lib.mkForce newNginx;
        # A nixpkgs update changes store paths all over the unit:
        systemd.services.nginx.environment.NGINX_RELOAD_TEST = "upgraded";
      };
      # Passes the build, but `nginx -t` rejects it:
      broken = {
        services.nginx.validateConfigFile = lib.mkForce false;
        services.nginx.virtualHosts.localhost.locations."= /broken".extraConfig = "not_a_directive;";
      };
    in
    {
      imports = [
        self.nixosModules.nginx
        ./stubs.nix
      ];

      config = {
        clan-destiny.nginx.enable = true;

        services.nginx = {
          package = oldNginx;
          virtualHosts.localhost = {
            default = true;
            root = webRoot;
            locations."/slow".extraConfig = "limit_rate ${slowRate};";
          };
        };

        specialisation.reconfigured.configuration = reconfigured;
        specialisation.broken.configuration = broken;
        specialisation.upgraded.configuration = upgraded;
        specialisation.upgraded-reconfigured.configuration = {
          imports = [
            reconfigured
            upgraded
          ];
        };
      };
    };

  testScript =
    { nodes, ... }:
    let
      switchToBase = "${nodes.machine.system.build.toplevel}/bin/switch-to-configuration test";
      specialisations = "${nodes.machine.system.build.toplevel}/specialisation";
      switchToReconfigured = "${specialisations}/reconfigured/bin/switch-to-configuration test";
      switchToBroken = "${specialisations}/broken/bin/switch-to-configuration test";
      switchToUpgraded = "${specialisations}/upgraded/bin/switch-to-configuration test";
      switchToUpgradedReconfigured = "${specialisations}/upgraded-reconfigured/bin/switch-to-configuration test";
    in
    # python
    ''
      def unit_property(unit, name):
          return machine.succeed(
              f"systemctl show --property={name} --value {unit}"
          ).strip()

      def master_exe(pid):
          return machine.succeed(f"readlink /proc/{pid}/exe").strip()

      def curl_reconfigured():
          machine.succeed(
              "${curl} --silent --fail http://127.0.0.1/reconfigured "
              "| grep --line-regexp reconfigured"
          )

      def journal_cursor():
          out = machine.succeed("journalctl --lines=1 --show-cursor --quiet")
          return out.strip().splitlines()[-1].removeprefix("-- cursor: ")

      def assert_reloaded(pid, cursor):
          machine.succeed(
              f"journalctl --after-cursor='{cursor}' --unit nginx.service "
              f"--grep 'reloading master process {pid}'"
          )
          assert unit_property("nginx.service", "ReloadResult") == "success"

      def start_slow_download(name):
          machine.succeed(
              f"systemd-run --unit={name} --property=RemainAfterExit=yes "
              f"${curl} --silent --fail --output /tmp/{name} http://127.0.0.1/slow"
          )
          machine.wait_until_succeeds(f"test -s /tmp/{name}")

      def assert_slow_download_completed(name):
          machine.wait_until_succeeds(
              f"systemctl show --property=SubState --value {name}.service "
              "| grep --line-regexp exited"
          )
          assert unit_property(f"{name}.service", "ExecMainStatus") == "0"
          machine.succeed(
              f"test $(stat --format=%s /tmp/{name}) = ${toString slowFileSize}"
          )

      machine.start()
      machine.wait_for_unit("nginx.service")
      machine.wait_for_open_port(80)

      with subtest("nginx starts from the stable path"):
          old_pid = unit_property("nginx.service", "MainPID")
          invocation_id = unit_property("nginx.service", "InvocationID")
          assert master_exe(old_pid) == "${oldNginx}/bin/nginx", master_exe(old_pid)
          machine.succeed(f"grep --text /etc/nginx/bin/nginx /proc/{old_pid}/cmdline")

      with subtest("a config change reloads nginx"):
          cursor = journal_cursor()
          machine.succeed("${switchToReconfigured}")
          curl_reconfigured()
          assert_reloaded(old_pid, cursor)
          assert unit_property("nginx.service", "MainPID") == old_pid
          assert unit_property("nginx.service", "InvocationID") == invocation_id

      with subtest("a rejected config fails the switch, nginx keeps its config"):
          machine.fail("${switchToBroken}")
          assert unit_property("nginx.service", "ReloadResult") != "success"
          assert unit_property("nginx.service", "ActiveState") == "active"
          assert unit_property("nginx.service", "MainPID") == old_pid
          curl_reconfigured()

      with subtest("a corrected config after a failed reload reloads nginx"):
          cursor = journal_cursor()
          machine.succeed("${switchToReconfigured}")
          assert_reloaded(old_pid, cursor)
          assert unit_property("nginx.service", "MainPID") == old_pid

      with subtest("start clients before the switch"):
          machine.succeed(
              "systemd-run --unit=probe "
              "${bash} -c 'while true; do "
              "${curl} --silent --fail --max-time 2 --output /dev/null http://127.0.0.1/ "
              "&& echo >> /tmp/probe-ok || echo >> /tmp/probe-failed; "
              "${sleep} 0.05; done'"
          )
          start_slow_download("slow")
          machine.wait_until_succeeds("test -s /tmp/probe-ok")

      with subtest("switch to the new package, the old master finishes its requests"):
          machine.succeed("${switchToUpgraded}")

          new_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert new_pid != old_pid, f"master process is still {old_pid}"
          assert master_exe(new_pid) == "${newNginx}/bin/nginx", master_exe(new_pid)
          assert unit_property("nginx.service", "ReloadResult") == "success"
          machine.succeed(f"kill -0 {old_pid}")

      with subtest("a config change during the drain reaches the new master"):
          cursor = journal_cursor()
          machine.succeed("${switchToUpgradedReconfigured}")
          curl_reconfigured()
          assert_reloaded(new_pid, cursor)
          machine.succeed(f"kill -0 {old_pid}")

      # systemd reads PIDFile= again after a reload, or when the old master
      # exits, whichever comes first.
      with subtest("the old master exits once it finished its requests"):
          machine.wait_until_fails(f"kill -0 {old_pid}")
          assert unit_property("nginx.service", "MainPID") == new_pid
          assert unit_property("nginx.service", "InvocationID") == invocation_id
          assert unit_property("nginx.service", "NRestarts") == "0"
          assert unit_property("nginx.service", "ActiveState") == "active"

      with subtest("clients did not see the switch"):
          assert_slow_download_completed("slow")
          machine.succeed("systemctl stop probe.service")
          machine.fail("test -e /tmp/probe-failed")

      with subtest("switching again does nothing"):
          machine.succeed("${switchToUpgradedReconfigured}")
          assert unit_property("nginx.service", "MainPID") == new_pid

      with subtest("systemctl reload without a new binary reloads nginx"):
          cursor = journal_cursor()
          machine.succeed("systemctl reload nginx.service")
          assert_reloaded(new_pid, cursor)
          assert unit_property("nginx.service", "MainPID") == new_pid

      with subtest("systemd restarts nginx without delay when the master dies"):
          start_slow_download("slow-killed")
          machine.succeed(f"kill -KILL {new_pid}")
          # Less than the slow download, the workers must not finish it:
          machine.wait_until_succeeds(
              "systemctl show --property=NRestarts --value nginx.service "
              "| grep --line-regexp 1",
              timeout=${toString restartTimeoutSec},
          )
          machine.wait_for_unit("nginx.service")
          machine.wait_for_open_port(80)

      with subtest("stopping nginx finishes the requests in flight"):
          start_slow_download("slow-stopped")
          machine.succeed("systemctl stop nginx.service")
          assert_slow_download_completed("slow-stopped")
          assert unit_property("nginx.service", "ActiveState") == "inactive"

      with subtest("nginx restarts when the new master dies during the drain"):
          machine.succeed("systemctl start nginx.service")
          machine.wait_for_open_port(80)
          old_pid = unit_property("nginx.service", "MainPID")
          invocation_id = unit_property("nginx.service", "InvocationID")
          start_slow_download("slow-drain")
          cursor = journal_cursor()
          machine.succeed("${switchToBase}")
          new_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert new_pid != old_pid, f"master process is still {old_pid}"
          machine.succeed(f"kill -0 {old_pid}")

          machine.succeed(f"kill -KILL {new_pid}")
          # Less than the slow download, the old master must not finish it:
          machine.wait_until_succeeds(
              "test $(systemctl show --property=InvocationID --value nginx.service) "
              f"!= {invocation_id}",
              timeout=${toString restartTimeoutSec},
          )
          machine.wait_for_unit("nginx.service")
          machine.wait_for_open_port(80)
          machine.succeed(
              f"journalctl --after-cursor='{cursor}' --unit nginx.service "
              f"--priority=err --grep 'new master process {new_pid} exited'"
          )
          restarted_pid = unit_property("nginx.service", "MainPID")
          assert master_exe(restarted_pid) == "${oldNginx}/bin/nginx", master_exe(restarted_pid)

      with subtest("stopping nginx during the drain is not a failure"):
          old_pid = restarted_pid
          start_slow_download("slow-drain-stopped")
          cursor = journal_cursor()
          machine.succeed("${switchToUpgraded}")
          new_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert new_pid != old_pid, f"master process is still {old_pid}"
          machine.succeed(f"kill -0 {old_pid}")

          machine.succeed("systemctl stop nginx.service")
          assert unit_property("nginx.service", "ActiveState") == "inactive"
          assert unit_property("nginx.service", "Result") == "success"
          machine.fail(
              f"journalctl --after-cursor='{cursor}' --unit nginx.service "
              "--priority=err --grep 'new master process'"
          )

      with subtest("the master of an upgrade upgrades again"):
          machine.succeed("systemctl start nginx.service")
          machine.wait_for_open_port(80)
          first_pid = unit_property("nginx.service", "MainPID")
          invocation_id = unit_property("nginx.service", "InvocationID")
          machine.succeed("${switchToBase}")
          second_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert second_pid != first_pid, f"master process is still {first_pid}"
          assert master_exe(second_pid) == "${oldNginx}/bin/nginx", master_exe(second_pid)
          machine.wait_until_fails(f"kill -0 {first_pid}")

          machine.succeed("${switchToUpgraded}")
          third_pid = machine.succeed("cat /run/nginx/nginx.pid").strip()
          assert third_pid != second_pid, f"master process is still {second_pid}"
          assert master_exe(third_pid) == "${newNginx}/bin/nginx", master_exe(third_pid)
          machine.wait_until_fails(f"kill -0 {second_pid}")
          assert unit_property("nginx.service", "MainPID") == third_pid
          assert unit_property("nginx.service", "InvocationID") == invocation_id
          assert unit_property("nginx.service", "ActiveState") == "active"

      with subtest("systemd never read an empty PID file"):
          machine.fail(
              "journalctl --unit nginx.service "
              "--grep 'PID.*/run/nginx/nginx.pid'"
          )
    '';
}
