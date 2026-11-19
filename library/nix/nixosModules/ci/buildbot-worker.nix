# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The build worker. The evaluations, the builds and the copies all run on this
# host, because nix cannot offload an evaluation. The results are then copied
# to the zone caches.
#
# The signing keys are on another host. This host holds the key whose forced
# command on that host is the signer.
#
# The worker account is not root, not a trusted nix user, and not in the build
# users group. Thus this module makes it an allowed nix user, sets the caches
# for the whole system, gives it a home, and lets it take a sleep inhibitor.
#
# Each step holds its own sleep lock around its command. The worker unit
# stops before a suspend and starts after the resume, so that the master sees
# a closed connection.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.buildbot-worker;
  cfgClanEvaluator = config.clan-destiny.ci.clan-evaluator;
  deployAgent = config.clan-destiny.ci.deploy-agent;
  ownership = self.lib.ci.ownership;
  inherit (config.lib.clan-destiny) ports usergroups;
  inherit (config.networking) hostName;

  generators = self.lib.ci.generators;
  inherit (generators) buildbotCommon buildbotWorkerPassword;

  buildbotCommonVars = config.clan.core.vars.generators.${buildbotCommon};
  buildbotWorkerVars = config.clan.core.vars.generators.${buildbotWorkerPassword cfg.name};
  inherit (config.lib.clan-destiny.ci-deploy-keys) mkKeyGenerator;

  # The worker trusts only the certificate authority of the clan, not the
  # system trust store, so it cannot send its password to another server.
  # Twisted reads a directory of `*.pem` files.
  trustRootsDir = pkgs.linkFarm "buildbot-pb-trust-roots" [
    {
      name = "ca.pem";
      path = buildbotCommonVars.files.pbTlsCaCert.path;
    }
  ];

  # The client endpoint is `tls:`, and the listener is `ssl:`. A worker
  # authenticates with its password, so there is no client certificate.
  connectionString = lib.concatStringsSep ":" [
    "tls"
    "host=${cfg.master.host}"
    "port=${toString cfg.master.port}"
    "trustRoots=${trustRootsDir}"
  ];

  workerTac = pkgs.writeText "clan-destiny-buildbot-worker.tac" ''
    import sys

    from pathlib import Path

    from twisted.application import service
    from twisted.python.log import ILogObserver, FileLogObserver

    from buildbot_worker.bot import Worker

    application = service.Application("buildbot-worker")
    application.setComponent(ILogObserver, FileLogObserver(sys.stdout).emit)

    # `buildmaster_host` and `port` must be None, else the worker ignores
    # `connection_string`.
    s = Worker(
        None,
        None,
        "${cfg.name}",
        Path("${buildbotWorkerVars.files.password.path}").read_text().strip(),
        "${cfg.baseDir}",
        ${toString cfg.keepaliveSec},
        umask=None,
        allow_shutdown=None,
        connection_string="${connectionString}",
    )
    s.setServiceParent(application)
  '';

  python = cfg.package.pythonModule;

  # The cache of the zone of this host only. A closure that this host no
  # longer has comes from this cache, from the upstream cache, or from a
  # build, and never over the link to another zone. The cache status of a job
  # gates no step, so the other zone caches change only the log.
  zoneCacheUrl = "http://${ownership.buildCacheOf (ownership.zoneOf hostName)}/";
in
{
  options.clan-destiny.ci.buildbot-worker = {
    enable = lib.mkEnableOption "the clan-destiny build worker";

    package = lib.mkOption {
      description = ''
        The buildbot-worker package. TLS needs the optional TLS dependency of
        Twisted.
      '';
      type = lib.types.package;
      default = pkgs.buildbot-worker;
      defaultText = lib.literalExpression "pkgs.buildbot-worker";
    };

    name = lib.mkOption {
      description = ''
        The name of this worker, and of its password generator. It is the
        machine name, so that the worker list of the master and the vars agree.
      '';
      type = lib.types.nonEmptyStr;
      default = hostName;
      defaultText = lib.literalMD "the machine name";
    };

    user = lib.mkOption {
      description = "The account of the worker.";
      type = lib.types.nonEmptyStr;
      default = "buildbot-worker";
    };

    baseDir = lib.mkOption {
      description = ''
        The work directory of the worker, and the home of its account. nix
        writes its caches there and fails when it cannot, so the account
        must be able to write it.
      '';
      type = lib.types.path;
      default = "/var/lib/buildbot-worker";
    };

    minFreeBytes = lib.mkOption {
      description = ''
        The free space, in bytes, below which nix starts a collection on this
        host. The fleet-wide timer does not limit the size of the store
        between two runs, and a full store makes every build fail.
      '';
      type = lib.types.ints.positive;
      default = 20 * 1024 * 1024 * 1024;
      defaultText = lib.literalMD "20 GiB";
    };

    maxFreeBytes = lib.mkOption {
      description = ''
        The free space, in bytes, at which a collection stops. Make it larger
        than `minFreeBytes`.
      '';
      type = lib.types.ints.positive;
      default = 60 * 1024 * 1024 * 1024;
      defaultText = lib.literalMD "60 GiB";
    };

    master = {
      host = lib.mkOption {
        description = ''
          The name of the master that the worker connects to. The certificate
          of the master must carry this name.
        '';
        type = lib.types.nonEmptyStr;
      };
      port = lib.mkOption {
        description = "The port of the worker listener of the master.";
        type = lib.types.port;
        default = ports.buildbot.master.pbTLS;
        defaultText = lib.literalMD "`buildbot.master.pbTLS`";
      };
    };

    keepaliveSec = lib.mkOption {
      description = "The interval of the keepalive pings to the master, in seconds.";
      type = lib.types.ints.positive;
      default = 600;
    };

    hostMessage = lib.mkOption {
      description = "The description of the host that the worker gives to the master.";
      type = lib.types.str;
      default = "clan-destiny build worker on ${hostName}";
      defaultText = lib.literalMD "a line naming this machine";
    };

    adminMessage = lib.mkOption {
      description = "The contact for this worker.";
      type = lib.types.str;
      default = "root@${hostName}";
      defaultText = lib.literalMD "root on this machine";
    };

    extraPackages = lib.mkOption {
      description = ''
        More packages to add to the PATH of the worker. Do not add the master
        package, which brings buildbot into the closure.
      '';
      type = with lib.types; listOf package;
      default = [ ];
    };

    inhibitSleep = lib.mkOption {
      description = ''
        Let the worker account take a logind block inhibitor. Each step takes
        the lock around its command. A lock on the unit would keep the host
        awake while the worker is connected.
      '';
      type = lib.types.bool;
      default = true;
    };
  };

  config = lib.mkMerge [
    {
      # The generator definitions that the master also uses.
      lib.clan-destiny.ci-buildbot-worker = {

        # The master and the worker need the same password, so the generator
        # is shared and named after the worker.
        mkPasswordGenerator = owner: {
          share = true;
          files.password = {
            inherit owner;
            mode = "0400";
          };
          runtimeInputs = [ pkgs.openssl ];
          script = ''
            openssl rand -hex 32 | tr -d '\n' > "$out/password"
          '';
        };

        # The toolbelt writes the certificate, so the generator has a hidden
        # persisted prompt and no script.
        caGenerator = {
          share = true;
          files.pbTlsCaCert.secret = false;
          prompts.pbTlsCaCert = {
            persist = true;
            type = "multiline";
            description = "The buildbot certificate authority certificate (PEM).";
          };
        };
      };
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = deployAgent.enable;
          message = ''
            clan-destiny.ci.buildbot-worker: the deploy agent is not enabled
            on ${hostName}. The pipeline runs its `reconcile-signatures` on
            this host, to add the signatures of this store to the copies of a
            zone cache that have none, and the integrity keys come from its
            policy file.
          '';
        }
      ];

      clan-destiny.sleep-inhibitors.enable = cfg.inhibitSleep;

      nix.settings = {
        # Without this, the daemon refuses every nix command of the worker.
        # Do not use `trusted-users` or the build users group: the daemon
        # treats both as root.
        allowed-users = [ cfg.user ];
        # Set the caches for the whole system. For an untrusted client, the
        # daemon filters the substituters of a command, and it ignores the
        # signature settings without an error.
        substituters = [ zoneCacheUrl ];
        trusted-substituters = [ zoneCacheUrl ];
        min-free = cfg.minFreeBytes;
        max-free = cfg.maxFreeBytes;
      };

      users = with usergroups.users.${cfg.user}; {
        groups.${cfg.user}.gid = lib.mkForce gid;
        users.${cfg.user} = {
          uid = lib.mkForce uid;
          group = cfg.user;
          extraGroups = lib.optional cfg.inhibitSleep "sleep-inhibitors";
          home = cfg.baseDir;
          createHome = true;
          isSystemUser = true;
          shell = pkgs.bash;
        };
      };

      clan.core.vars.generators = {
        ${buildbotCommon} = config.lib.clan-destiny.ci-buildbot-worker.caGenerator;
        ${buildbotWorkerPassword cfg.name} =
          config.lib.clan-destiny.ci-buildbot-worker.mkPasswordGenerator cfg.user;
        # The private half of the key that can only pin a garbage collection
        # root on a cache host, and add there a signature that verifies. A
        # compromise of the master reaches this account, so this key must not
        # do more.
        ${generators.deployRegisterRootKey} = mkKeyGenerator cfg.user;
        # The private half of the key whose forced command is the signer. The
        # signer decides; this key holds no signing key.
        ${generators.signerSignRequestKey} = mkKeyGenerator cfg.user;
      };

      systemd.services.buildbot-worker = {
        description = "clan-destiny buildbot worker";
        after = [
          "network-online.target"
          "nix-daemon.socket"
        ];
        wants = [ "network-online.target" ];
        wantedBy = [ "multi-user.target" ];
        # Stop before a suspend, while the network is up, so that the master
        # sees the connection close. Else the master keeps the connection and
        # gives the next build to a host that sleeps. A running step holds a
        # block inhibitor, so this stops no step.
        conflicts = [ "sleep.target" ];
        before = [ "sleep.target" ];
        path = [
          pkgs.git
          pkgs.nix
          pkgs.openssh
          # `systemd-inhibit`, around the commands of the steps.
          pkgs.systemd
          # `reconcile-signatures`, with the nix of this host.
          deployAgent.package
        ]
        # `clan-destiny-eval-jobs`, the client of the socket of the evaluator.
        # The evaluation step runs it on this host.
        ++ lib.optional cfgClanEvaluator.enable cfgClanEvaluator.package
        ++ cfg.extraPackages;
        environment = {
          PYTHONPATH = "${python.withPackages (_: [ cfg.package ])}/${python.sitePackages}";
          HOME = cfg.baseDir;
          # The `--config` of the deploy agent, for its integrity keys.
          CLAN_DESTINY_DEPLOY_AGENT_CONFIG = deployAgent.policyFile;
          # Do not set `NIX_REMOTE`. An empty value selects the local store,
          # and `store = auto` already selects the daemon.
          XDG_CACHE_HOME = "${cfg.baseDir}/.cache";
        };
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            "${python.pkgs.twisted}/bin/twistd"
            "--nodaemon"
            "--pidfile="
            "--python=${workerTac}"
          ];
          User = cfg.user;
          Group = cfg.user;
          WorkingDirectory = cfg.baseDir;
          # A build that uses all the memory must not stop the worker. Else
          # the master sees a lost worker instead of a failed build.
          OOMPolicy = "continue";
          # When the master refuses its login, the worker exits with status 0,
          # and `on-failure` would leave it stopped, so use `always` to try to
          # reconnect to the master. Note that systemd does not restart a unit
          # that it stopped itself, such as the stop before a suspend.
          Restart = "always";
          RestartSec = "5s";
        };
        preStart = ''
          mkdir -p "${cfg.baseDir}/info" "${cfg.baseDir}/.cache"
          ln -sf "${pkgs.writeText "buildbot-worker-host" cfg.hostMessage}" \
            "${cfg.baseDir}/info/host"
          ln -sf "${pkgs.writeText "buildbot-worker-admin" cfg.adminMessage}" \
            "${cfg.baseDir}/info/admin"
        '';
      };

      # Starts the worker after a resume. `sleep.target` pulls this unit in,
      # and the unit stops when the target stops, at the resume
      # (`systemd.special(7)`). `--no-block`, because this runs in the
      # transaction that ends the sleep.
      systemd.services.buildbot-worker-resume = {
        description = "Start the clan-destiny buildbot worker after a resume";
        wantedBy = [ "sleep.target" ];
        before = [ "sleep.target" ];
        unitConfig.StopWhenUnneeded = true;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/true";
          ExecStop = "${config.systemd.package}/bin/systemctl start --no-block buildbot-worker.service";
        };
      };
    })
  ];
}
