# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The gitolite `post-receive` hook that tells the buildbot master that a
# reference moved.
#
# The hook is installed for every repository. It does something only when the
# gitolite configuration sets `option ENV.BUILDBOT_NOTIFY = 1` for the
# repository, which gitolite gives to the hook as `GL_OPTION_BUILDBOT_NOTIFY`.
#
# The shell script buffers the pushed references so that a retry can read them
# again. The hook never makes a push fail.
#
# The wait between two attempts starts at `retryDelaySec` and doubles each
# time. `timeoutSec` limits each attempt, so a master that hangs cannot hold
# the push.
#
# gitolite and the master run on the same host. The hook reads the password
# file of the master through a group, because one file cannot have two owners.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.gitolite-hook;
  cfgGitolite = config.services.gitolite;
  cfgBuildbotMaster = config.clan-destiny.ci.buildbot-master;
  ownership = self.lib.ci.ownership;
  inherit (config.lib.clan-destiny) ports;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  generators = self.lib.ci.generators;
  buildbotCommonVars = config.clan.core.vars.generators.${generators.buildbotCommon};
  buildbotChangeSourceVars = config.clan.core.vars.generators.${generators.buildbotChangeSource};

  # Twisted reads a directory of `*.pem` files.
  trustRootsDir = pkgs.linkFarm "buildbot-change-source-trust-roots" [
    {
      name = "ca.pem";
      path = buildbotCommonVars.files.pbTlsCaCert.path;
    }
  ];

  postReceive = pkgs.writeShellApplication {
    name = "post-receive";
    runtimeInputs = [
      cfg.package
      pkgs.coreutils
    ];
    text = ''
      if [ "''${GL_OPTION_BUILDBOT_NOTIFY:-0}" != 1 ]; then
        exit 0
      fi

      buffer="$(mktemp -t gitolite-post-receive.XXXXXXXXXX)" || {
        printf >&2 'post-receive: could not buffer the pushed references\n'
        exit 0
      }
      trap 'rm -f "$buffer"' EXIT
      cat >"$buffer"

      notify() {
        clan-destiny-git-changesource \
          --master ${lib.escapeShellArg "${cfg.master.host}:${toString cfg.master.port}"} \
          --trust-roots ${trustRootsDir} \
          --username ${lib.escapeShellArg cfg.username} \
          --password-file ${buildbotChangeSourceVars.files.password.path} \
          --repository "${cfg.repositoryBase}/$GL_REPO" \
          --project "$GL_REPO" \
          --timeout ${toString cfg.timeoutSec} \
          <"$buffer"
      }

      delay=${toString cfg.retryDelaySec}
      for attempt in $(seq 1 ${toString cfg.attempts}); do
        if notify; then
          exit 0
        fi
        printf >&2 'post-receive: the orchestrator was not told (attempt %s of %s)\n' \
          "$attempt" ${toString cfg.attempts}
        if [ "$attempt" -lt ${toString cfg.attempts} ]; then
          sleep "$delay"
          delay=$((delay * 2))
        fi
      done
      printf >&2 'post-receive: giving up; force an evaluation to build this push\n'
      exit 0
    '';
  };
in
{
  options.clan-destiny.ci.gitolite-hook = {
    enable = lib.mkEnableOption "the post-receive hook that tells the clan-destiny buildbot master that a reference moved";

    package = lib.mkOption {
      description = "The package that provides `clan-destiny-git-changesource`.";
      type = lib.types.package;
      default = destiny-core'.buildbot-changesource;
      defaultText = lib.literalMD "the change source package from destiny-core";
    };

    master = {
      host = lib.mkOption {
        description = ''
          The name of the buildbot master that the hook connects to. The
          certificate of the master must carry this name.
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

    username = lib.mkOption {
      description = "The login of the change source on the master.";
      type = lib.types.nonEmptyStr;
      default = "gitolite";
    };

    repositoryBase = lib.mkOption {
      description = ''
        The prefix of the repository URL in a change: the hook appends the
        gitolite name of the repository to it. The master builds only the
        changes whose URL is the repository of the ownership table.
      '';
      type = lib.types.nonEmptyStr;
      default = "git+ssh://gitolite@gitolite.kalessin.fr";
    };

    timeoutSec = lib.mkOption {
      description = ''
        The maximum time of one attempt, in seconds: the connection, the login
        and the acknowledgement of every change.
      '';
      type = lib.types.ints.positive;
      default = 10;
    };

    attempts = lib.mkOption {
      description = ''
        The number of attempts before the hook stops. With the defaults, the
        waits are 5 and 10 seconds, and the hook stops after 45 seconds or
        less.
      '';
      type = lib.types.ints.positive;
      default = 3;
    };

    retryDelaySec = lib.mkOption {
      description = "The wait before the second attempt, in seconds. Each subsequent wait is two times longer.";
      type = lib.types.ints.positive;
      default = 5;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfgGitolite.enable;
        message = ''
          clan-destiny.ci.gitolite-hook is enabled on a host that runs no
          gitolite, so the hook would be installed nowhere.
        '';
      }
      {
        assertion = cfgBuildbotMaster.enable;
        message = ''
          clan-destiny.ci.gitolite-hook reads the change password through the
          orchestrator's own file, so it has to run on the orchestrator's host.
        '';
      }
      {
        assertion = lib.hasPrefix "${cfg.repositoryBase}/" ownership.repository;
        message = ''
          clan-destiny.ci.gitolite-hook: a push to clan-destiny would carry
          the URL `${cfg.repositoryBase}/<repository>`, and the orchestrator
          builds `${ownership.repository}`. Every push would be recorded and
          none built.
        '';
      }
    ];

    services.gitolite.commonHooks = [ "${postReceive}/bin/post-receive" ];

    users.users.${cfgGitolite.user}.extraGroups = [ cfgBuildbotMaster.changeSourceGroup ];
  };
}
