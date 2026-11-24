# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Set some common Nginx options and integrates with the certbot-vault-gandi
# module by adding a vault-agent sidecar to pull TLS certificates from Vault.
{ config, lib, pkgs, utils, ... }:
let
  inherit (config.lib.clan-destiny) ports;

  cfg = config.clan-destiny.nginx;
  vars = config.clan.core.vars.generators.clan-destiny-nginx;

  hasCertbotDomains = builtins.length cfg.certbotDomains > 0;

  nginxHome = config.users.users.${nginxUser}.home;
  nginxUser = config.services.nginx.user;
  nginxGroup = config.services.nginx.group;
  nginxPidFile = "/run/nginx/nginx.pid"; # hardcoded in the NixOS nginx module
  # In the runtime directory, which systemd removes once nginx is stopped:
  nginxStoppingFile = "/run/nginx/stopping";

  proxyTimeout = "3s";
  workerShutdownTimeoutSec = 300;
  newMasterStartTimeoutSec = 30;
  # Stopping nginx cuts the requests that still run after this:
  stopTimeoutSec = 30;
  stopKillTimeoutSec = 5;
  # How long an upgrade waits for the old master of a previous upgrade:
  drainTimeoutSec = workerShutdownTimeoutSec + 10;

  # USR2 makes nginx exec its argv[0]: start it from a path that follows
  # `services.nginx.package` instead of a store path, so that the new master
  # runs the new binary and nginx.service does not change on upgrades.
  nginxBin = "/etc/nginx/bin/nginx";
  # nginx ignores USR2 when its parent is the process that started it, so it
  # has to daemonize, and the NixOS module hardcodes `daemon off`:
  nginxConfigFile = "/etc/nginx/nginx-daemon.conf";
  nginxCommand = "${nginxBin} -c ${nginxConfigFile}";

  nginxDaemonConfig =
    pkgs.runCommand "nginx-daemon.conf"
      { upstreamConfig = config.environment.etc."nginx/nginx.conf".source; }
      ''
        if ! grep --quiet --line-regexp 'daemon off;' "$upstreamConfig"; then
          echo "no \`daemon off;\` line in $upstreamConfig, consider deleting this derivation" >&2
          exit 1
        fi
        sed 's/^daemon off;$/daemon on;/' "$upstreamConfig" > "$out"
      '';

  # Runs on stop and restart only: when the master dies systemd skips ExecStop
  # and sends KillSignal to the workers, so that nginx restarts without delay.
  # The old master of an upgrade is not waited for.
  nginxStop = pkgs.writeShellScript "nginx-stop" ''
    # Unset when the master exited by itself:
    if [ -z "''${MAINPID:-}" ]; then
      exit 0
    fi
    # nginx-reload must not take the exit of the master for a failure:
    ${pkgs.coreutils}/bin/touch ${nginxStoppingFile}
    kill -QUIT "$MAINPID" || exit 0
    ${pkgs.coreutils}/bin/timeout ${toString stopTimeoutSec} \
      ${pkgs.coreutils}/bin/tail --pid="$MAINPID" --follow /dev/null || true
  '';

  # nginx writes its PID file after its first process exits, systemd would
  # read it empty and log it:
  nginxWaitPidFile = pkgs.writeShellScript "nginx-wait-pid-file" ''
    if ! ${pkgs.coreutils}/bin/timeout ${toString newMasterStartTimeoutSec} \
      ${pkgs.bash}/bin/bash -c \
      'until [ -s ${nginxPidFile} ]; do ${pkgs.coreutils}/bin/sleep 0.1; done'
    then
      echo "nginx did not write ${nginxPidFile} after ${toString newMasterStartTimeoutSec}s, see the nginx error log" >&2
      exit 1
    fi
  '';

  nginxReload = pkgs.writers.writePython3Bin "nginx-reload" {
    libraries = [ pkgs.python3Packages.click ];
    makeWrapperArgs = [
      "--unset"
      "PYTHONPATH"
    ];
  } (builtins.readFile ./reload.py);
in
{
  options.clan-destiny.nginx = {
    enable = lib.mkEnableOption "Configure and enable nginx";
    certsDirectory = lib.mkOption {
      type = lib.types.path;
      default = "${nginxHome}/certs";
      description = ''
        Directory where TLS certificates are saved (one sub-directory per
        domain in `certbotDomains`).
      '';
    };
    certbotDomains = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        List of certificates maintained by certbot to pull from Vault.

        For each domain the following files are written to the `certs/<domain>`
        directory within Nginx's home directory:

        - key.pem;
        - chain.pem.
      '';
    };
    resolver.enable = lib.mkOption {
      description = ''
        Start a local unbound instance and configure Nginx to use it.
      '';
      default = false;
      type = lib.types.bool;
    };
  };

  config = lib.mkIf cfg.enable {
    clan.core.vars.generators.clan-destiny-nginx = lib.mkIf hasCertbotDomains {
      files.vaultRoleId.owner = "nginx";
      files.vaultSecretId.owner = "nginx";
      prompts.vaultRoleId = {
        persist = true;
        description = "The Vault Role ID for certbot-vault";
        type = "hidden";
      };
      prompts.vaultSecretId = {
        persist = true;
        description = "The Vault Secret ID for certbot-vault";
        type = "hidden";
      };
    };

    clan-destiny.certbot-vault-agents.nginx = lib.mkIf hasCertbotDomains {
      roleIdFilePath = vars.files.vaultRoleId.path;
      secretIdFilePath = vars.files.vaultSecretId.path;
      domains = cfg.certbotDomains;
      certsDirectory = cfg.certsDirectory;
      user = nginxUser;
      group = nginxGroup;
    };

    # This will reload nginx for each certificate update because I couldn't
    # think of an easy way to coalesce changes for multiple certificates, other
    # than using watchman, which feels heavy handed. I kinda feel that there
    # should be an option in systemd.path to wait some amount of time after a
    # change before activating the related unit. See also:
    #
    # - somewhat related: https://github.com/systemd/systemd/issues/20818
    #
    # Maybe that's not too hard to implement: you could store state on
    # `struct Path` and use the event loop to delay activation.
    systemd.paths.nginx-reload-certs = lib.mkIf hasCertbotDomains {
      pathConfig.PathChanged =
        let
          mkPair = domain: [
            (lib.concatStringsSep "/" [
              cfg.certsDirectory
              domain
              "chain.pem"
            ])
            (lib.concatStringsSep "/" [
              cfg.certsDirectory
              domain
              "key.pem"
            ])
          ];
        in
        lib.lists.flatten (map mkPair cfg.certbotDomains);
      wantedBy = [ "nginx.service" ];
    };

    systemd.services.nginx-reload-certs = lib.mkIf hasCertbotDomains {
      description = "Reload Nginx when TLS certificates are updated";
      serviceConfig = {
        Type = "oneshot";
        ExecCondition = "/run/current-system/systemd/bin/systemctl -q is-active nginx.service";
        ExecStart = "/run/current-system/systemd/bin/systemctl reload nginx.service";
      };
    };

    systemd.services.nginx = {
      # Retry forever with exponential backoff:
      startLimitIntervalSec = lib.mkForce 0;
      serviceConfig = {
        # Also when the master exits with 0, e.g. after the new master of an
        # upgrade exited and the old master finished its requests:
        Restart = lib.mkForce "always";
        RestartSec = lib.mkForce "2s";
        RestartSteps = lib.mkForce 10;
        RestartMaxDelaySec = lib.mkForce "60s";
        # SIGQUIT lets nginx finish its requests, then systemd sends SIGTERM,
        # a fast shutdown, to what is left:
        ExecStop = nginxStop;
        # Applies to ExecStop, then again to SIGTERM:
        TimeoutStopSec = toString (stopTimeoutSec + stopKillTimeoutSec);
        Type = "forking";
        ExecStart = lib.mkForce nginxCommand;
        ExecStartPost = nginxWaitPidFile;
        ExecReload = lib.mkForce (
          utils.escapeSystemdExecArgs [
            "${nginxReload}/bin/nginx-reload"
            "--binary"
            nginxBin
            "--config"
            nginxConfigFile
            "--pid-file"
            nginxPidFile
            "--stopping-file"
            nginxStoppingFile
            "--start-timeout"
            (toString newMasterStartTimeoutSec)
            "--drain-timeout"
            (toString drainTimeoutSec)
          ]
        );
        # systemd applies it to ExecReload too, which can wait for the old
        # master of a previous upgrade:
        TimeoutStartSec = toString (drainTimeoutSec + newMasterStartTimeoutSec + 30);
        # The new master of an upgrade is a child of the old one, systemd
        # reads this file again after a reload, or when the old master exits:
        PIDFile = nginxPidFile;
      };
      # switch-to-configuration reloads nginx.service when the unit changes,
      # instead of a restart. The new master is a child of the old one: changes
      # to the user or the sandbox need a manual restart. So does a master
      # that another ExecStart started: nginx-reload fails on it.
      reloadIfChanged = true;
      restartTriggers = [
        config.services.nginx.package
        nginxDaemonConfig
      ];
      preStart = lib.mkForce ''
        ${config.services.nginx.preStart}
        ${nginxCommand} -t
      '';
    };

    environment.etc."nginx/bin/nginx".source = "${config.services.nginx.package}/bin/nginx";
    environment.etc."nginx/nginx-daemon.conf".source = nginxDaemonConfig;

    services.nginx = {
      enable = true;
      appendConfig = ''
        worker_shutdown_timeout ${toString workerShutdownTimeoutSec}s;
      '';
      resolver.addresses = lib.mkIf cfg.resolver.enable [
        "127.0.0.1:${toString ports.unbound}"
      ];
      recommendedTlsSettings = true;
      recommendedOptimisation = true;
      recommendedGzipSettings = true;
      recommendedProxySettings = true;
      proxyTimeout = proxyTimeout;
    };

    # Only request unbound when nginx actually wants the resolver; don't force
    # it off otherwise, or we clobber another module that needs unbound on the
    # same host (e.g. pihole-ftl on nsrv-sfo-jaguar uses it as its upstream).
    services.unbound.enable = lib.mkIf cfg.resolver.enable true;
  };
}
