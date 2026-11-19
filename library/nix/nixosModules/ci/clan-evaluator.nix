# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The evaluator: a socket-activated service that resolves a git reference,
# evaluates the commit, and records the closure of each machine.
#
# The evaluator holds no key, and it does not decide who can deploy what. The
# signer resolves the reference again and applies its own policy table. The
# signer uses only one fact from the evaluator: at commit C, machine M is path
# P.
#
# The evaluation runs the pushed tree, so it runs as its own uid, on a host
# that has no signing key. The signer is on another host and reads the record
# through `clan-signer-store.nix`.
#
# One uid evaluates every reference, so an escape from one evaluation can
# affect the next one. To limit this, the uid cannot write a file that nix or
# git reads as configuration. It can only write its cache directory.
#
# The service owns the record store. A record is a fact about a commit, so one
# directory serves every signing policy.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.clan-evaluator;
  ownership = self.lib.ci.ownership;
  cfgGitCredential = config.lib.clan-destiny.ci-git-credential;
  inherit (config.lib.clan-destiny) usergroups;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  user = "clan-evaluator";
  runtimeDir = "clan-evaluator";
  socketPath = "/run/${runtimeDir}/sock";
  stateDir = "/var/lib/${user}";
  gcRootsDir = "${stateDir}/gcroots";

  # The state directory has mode 0700, and the account of the signer reads the
  # records, so the records have their own directory.
  recordsDir = "/var/lib/clan-evaluations";

  # The timeouts and their total. These are constants and not options: the
  # step of the buildbot master on another host reads `deadlineSec` through
  # `config.lib`. `validate-config` checks that the deadline covers the sum.
  timeouts = rec {
    # A `git ls-remote` to a git server that does not answer.
    lsRemoteTimeoutSec = 15;
    # `nix flake metadata` fetches the tree into the store. The first clone
    # into an empty cache takes much longer than `git ls-remote`.
    sourceTimeoutSec = 600;
    # nix-eval-jobs, stopped by a watchdog. One machine takes about twelve
    # minutes when the caches are empty, and the memory budget can make the
    # machines evaluate one after the other.
    evaluateTimeoutSec = 7200;
    # How long a peer has to send its request.
    requestTimeoutSec = 30;
    # How long a process has to stop, after SIGTERM and again after SIGKILL.
    graceSec = 60;
    # The longest time of an answer of the service.
    deadlineSec = lsRemoteTimeoutSec + sourceTimeoutSec + evaluateTimeoutSec + 2 * graceSec;
    # The deadline of the client. It is longer than the deadline of the
    # service, so that the step reports the failure of the service.
    clientTimeoutSec = deadlineSec + 60;
    # The `maxTime` of the step, for when neither of the two answers.
    stepMaxTimeSec = clientTimeoutSec + 60;
  };

  # An empty directory that root owns and that is read-only. nix and git find
  # no configuration in it.
  emptyConfig = "${pkgs.emptyDirectory}";

  configFile = cfg.package.writeConfig {
    name = "clan-evaluator.json";
    config = {
      # The caller does not give the repository, so the caller cannot change
      # which commit a reference resolves to.
      inherit (ownership) repository;
      inherit gcRootsDir stateDir recordsDir;
      inherit (cfg)
        flakeAttr
        nonMachinesPattern
        workers
        maxMemorySizeMib
        recordsKept
        recordsMax
        peerUsers
        inhibitSleep
        ;
      inherit (timeouts)
        lsRemoteTimeoutSec
        sourceTimeoutSec
        evaluateTimeoutSec
        requestTimeoutSec
        graceSec
        deadlineSec
        ;
    };
  };
in
{
  options.clan-destiny.ci.clan-evaluator = {
    enable = lib.mkEnableOption ''
      the evaluator on this host. nix cannot offload an evaluation, so this
      host must have the processors and the store that the evaluation needs
    '';

    package = lib.mkOption {
      description = ''
        The package of the evaluator. It contains the service and the client
        of its socket. It does not contain buildbot.
      '';
      type = lib.types.package;
      default = destiny-core'.buildbot-evaluator;
      defaultText = lib.literalMD "the evaluator package from destiny-core";
    };

    flakeAttr = lib.mkOption {
      description = "The flake output that the evaluation reads.";
      type = lib.types.nonEmptyStr;
      default = "nixosConfigurations";
    };

    nonMachinesPattern = lib.mkOption {
      description = ''
        A regular expression for the names of `flakeAttr` that are not
        machines of the clan. The evaluator reports the machines of a commit
        that the caller did not ask for, and a name that fully matches this
        pattern is not one of them. The default matches the installer images
        of `flake.nix`.
      '';
      type = lib.types.nonEmptyStr;
      default = "nixos-installer-.*";
    };

    socketGroup = lib.mkOption {
      description = ''
        The group that can connect to the socket: the group of the build
        worker.
      '';
      type = lib.types.nonEmptyStr;
      default = "buildbot-worker";
    };

    peerUsers = lib.mkOption {
      description = ''
        The accounts that the service accepts a connection from. The service
        checks the credentials that the kernel recorded at connect time. If
        the socket group gets a new member, that member cannot connect.
      '';
      type = with lib.types; listOf nonEmptyStr;
      default = [ cfg.socketGroup ];
      defaultText = lib.literalMD "the one member of `socketGroup`";
    };

    signerGroup = lib.mkOption {
      description = ''
        The group that can read the record store. The account that the signer
        uses on this host is a member.
      '';
      type = lib.types.nonEmptyStr;
      default = cfgGitCredential.group;
      defaultText = lib.literalMD "the continuous integration group";
    };

    workers = lib.mkOption {
      description = ''
        The number of nix-eval-jobs workers. A worker evaluates one machine at
        a time, so set this to the number of processors of this host.
      '';
      type = lib.types.ints.positive;
      # The nix-eval-jobs default is one, which evaluates the machines one
      # after the other.
      default = 8;
      defaultText = lib.literalMD "`8`, this host's processor count";
    };

    maxMemorySizeMib = lib.mkOption {
      description = ''
        The memory budget of one worker, in MiB. A worker that uses more than
        its part restarts after its job. A worker that uses more than
        `workers * maxMemorySizeMib` is stopped, and its machine is evaluated
        again alone.
      '';
      type = lib.types.ints.positive;
      default = 4096;
    };

    recordsKept = lib.mkOption {
      description = ''
        How many commits the record store keeps for each reference. The
        signer refuses a request whose record is gone. The count is for each
        reference, so many pushes to one branch cannot remove the records of
        another branch.
      '';
      type = lib.types.ints.positive;
      default = 30;
    };

    recordsMax = lib.mkOption {
      description = ''
        The maximum number of records of all the references. The oldest
        records go first, with their garbage collection roots and logs.
      '';
      type = lib.types.ints.positive;
      default = 200;
    };

    inhibitSleep = lib.mkOption {
      description = ''
        Hold a logind block inhibitor around the evaluation process. The lock
        is not on the service, because the service runs all the time.
      '';
      type = lib.types.bool;
      default = true;
    };
  };

  config = lib.mkMerge [
    {
      lib.clan-destiny.ci-clan-evaluator = {
        inherit recordsDir socketPath timeouts;
        recordsGroup = cfg.signerGroup;
      };
    }

    (lib.mkIf cfg.enable {
      clan-destiny.sleep-inhibitors.enable = cfg.inhibitSleep;
      clan-destiny.ci.git-credential.enable = true;

      # An allowed user, not a trusted user, so that the account cannot turn
      # off the signature check.
      nix.settings.allowed-users = [ user ];

      users = {
        groups.${user}.gid = lib.mkForce usergroups.users.${user}.gid;
        users.${user} = {
          uid = lib.mkForce usergroups.users.${user}.uid;
          group = user;
          extraGroups = [
            cfg.signerGroup
          ]
          ++ lib.optional cfg.inhibitSleep "sleep-inhibitors";
          isSystemUser = true;
          # The home is `/var/empty`. The environment of the service sends
          # the files of nix and git to other directories.
          createHome = false;
        };
      };

      # systemd makes the runtime directory 0755 when nothing else creates it,
      # and it sets the mode of the socket after the bind. The record store
      # is setgid, so that a new record gets the group of the signer. The
      # service removes the gcroots of a record with the record, so the
      # gcroots directory has no age.
      systemd.tmpfiles.rules = [
        "d /run/${runtimeDir} 0750 ${user} ${cfg.socketGroup} - -"
        "d ${recordsDir} 2750 ${user} ${cfg.signerGroup} - -"
        "d ${gcRootsDir} 0700 ${user} ${user} - -"
      ];

      systemd.sockets.clan-evaluator = {
        description = "Socket of the clan-destiny evaluator";
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          ListenStream = socketPath;
          FileDescriptorName = "clan-destiny-evaluator";
          SocketUser = user;
          SocketGroup = cfg.socketGroup;
          SocketMode = "0660";
          Accept = "no";
        };
      };

      systemd.services.clan-evaluator = {
        description = "Evaluate the clan-destiny machine closures";
        # Start at boot, so that an account of `peerUsers` that does not
        # exist makes the service fail at once.
        wantedBy = [ "multi-user.target" ];
        requires = [ "clan-evaluator.socket" ];
        after = [
          "clan-evaluator.socket"
          "network-online.target"
          "nix-daemon.socket"
        ];
        wants = [ "network-online.target" ];
        path = [
          pkgs.git
          pkgs.openssh
        ];
        # The git credential, and no system or global git configuration. The
        # signer uses the same environment. Passed here rather than through
        # `serviceConfig` to avoid quoting & splitting issues.
        environment = cfgGitCredential.environment;
        serviceConfig = {
          ExecStart = "${cfg.package}/bin/clan-destiny-evaluator serve";
          Environment = [
            # A credential, so that the service cannot read a configuration
            # from another path.
            "CLAN_DESTINY_EVALUATOR_CONFIG=%d/config"
            # When this is set, nix reads no user configuration from the XDG
            # directories. A setting there, `plugin-files` too, would apply to
            # every later evaluation.
            "NIX_USER_CONF_FILES=/dev/null"
            # nix reads the user registry and `trusted-settings.json` from
            # these directories.
            "XDG_CONFIG_HOME=${emptyConfig}"
            "XDG_DATA_HOME=${emptyConfig}"
            "XDG_STATE_HOME=${emptyConfig}"
            # The git clones and the caches of nix.
            "XDG_CACHE_HOME=%C/${user}"
          ];
          LoadCredential = [ "config:${configFile}" ];
          User = user;
          Group = user;
          StateDirectory = user;
          StateDirectoryMode = "0700";
          CacheDirectory = user;
          CacheDirectoryMode = "0700";
          ReadWritePaths = [ recordsDir ];
          # The service stays up, so it reads the accounts of `peerUsers` once,
          # when it starts.
          Restart = "on-failure";
          RestartSec = "5s";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = "strict";
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "noaccess";
          ProtectSystem = "strict";
          RemoveIPC = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [ "@system-service" ];
        };
      };
    })
  ];
}
