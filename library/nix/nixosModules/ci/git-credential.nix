# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The read-only git credential of the evaluator and the signer, and the
# environment that their git commands run in.
#
# The key can only read repositories that every machine of the clan can
# already read. Thus all the continuous integration services of a host share
# one key through a group. The signing key is not in that group.
#
# The evaluator module and the signer module both set `enable` here. Two
# modules cannot declare the same generator without duplicating it.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.git-credential;
  generator = self.lib.ci.generators.ciGitKey;
  inherit (config.lib.clan-destiny) usergroups;

  keyFile = config.clan.core.vars.generators.${generator}.files.privateKey.path;

  # `-F /dev/null` ignores the ssh configuration files, and `IdentitiesOnly`
  # offers only this key. A service has no home, so give the known hosts file
  # explicitly for the strict host key check.
  sshCommand = lib.concatStringsSep " " [
    "ssh"
    "-F /dev/null"
    "-i ${keyFile}"
    "-o IdentitiesOnly=yes"
    "-o BatchMode=yes"
    "-o StrictHostKeyChecking=yes"
    "-o UserKnownHostsFile=${cfg.knownHostsFile}"
    # Ensure `cfg.knownHostsFile` is the only being honored:
    "-o GlobalKnownHostsFile=/dev/null"
    "-o ConnectTimeout=${toString cfg.connectTimeoutSec}"
  ];

  # git reads no system or global configuration file. A `url.<base>.insteadOf`
  # in one of them could send a request to another server.
  environment = {
    GIT_SSH_COMMAND = sshCommand;
    GIT_CONFIG_NOSYSTEM = "1";
    GIT_CONFIG_GLOBAL = "/dev/null";
  };
in
{
  options.clan-destiny.ci.git-credential = {
    enable = lib.mkEnableOption ''
      the read-only git credential of the continuous integration services on
      this host. The evaluator and the signer enable it
    '';

    group = lib.mkOption {
      description = ''
        The group that can read the private half. Every continuous integration
        service on this host is a member.
      '';
      type = lib.types.nonEmptyStr;
      default = "clan-destiny-ci";
    };

    knownHostsFile = lib.mkOption {
      description = ''
        The file that holds the host key of the git server. The strict host
        key check reads this file only, so a missing entry makes the
        connection fail.
      '';
      type = lib.types.path;
      default = "/etc/ssh/ssh_known_hosts";
      defaultText = lib.literalMD "the system known hosts file";
    };

    connectTimeoutSec = lib.mkOption {
      description = ''
        How long ssh waits for the git server, in seconds.
      '';
      type = lib.types.ints.positive;
      default = 10;
    };
  };

  config = lib.mkMerge [
    {
      lib.clan-destiny.ci-git-credential = {
        inherit environment sshCommand;
        inherit generator;
        inherit (cfg) group;
        publicKeyPath = config.clan.core.vars.generators.${generator}.files.publicKey.path;
      };
    }

    # The activation fails when the group of a secret does not exist, so
    # declare the group with the generator.
    (lib.mkIf cfg.enable {
      users.groups.${cfg.group}.gid = lib.mkForce usergroups.groups.${cfg.group}.gid;

      clan.core.vars.generators.${generator} = {
        share = true;
        files = {
          publicKey.secret = false;
          privateKey = {
            # Many service accounts read the key, and none can write it.
            owner = "root";
            inherit (cfg) group;
            mode = "0440";
          };
        };
        runtimeInputs = [ pkgs.openssh ];
        script = ''
          ssh-keygen -t ed25519 -N "" -C "clan-destiny-ci" -f "$out/key"
          mv "$out/key" "$out/privateKey"
          mv "$out/key.pub" "$out/publicKey"
        '';
      };
    })
  ];
}
