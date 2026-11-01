# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The build host half of the signer: the account that the signer uses to
# reach the nix store and the evaluation records of this host.
#
# A signature goes into the store that holds the path, so the signer connects
# to this store over `ssh-ng`. The forced command of the account accepts these
# two requests and refuses all others.
#
# The signer opens this connection, never the caller. The caller is the build
# worker on this host. If the caller gave the store, it could choose the hash,
# size and references that the signature covers.
#
# The account is an allowed nix user, not a trusted user. `Op::AddSignatures`
# has no trust check.
#
# A trusted user of this nix daemon can write any bytes at an input-addressed
# path, and the signer then signs them with the admin key. Thus an assertion
# limits the trusted users to root, and to the remote-builder account when
# the administrator administers all its clients.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.clan-signer-store;
  generators = self.lib.ci.generators;
  inventory = self.lib.inventory;
  ownership = self.lib.ci.ownership;
  cfgEvaluator = config.lib.clan-destiny.ci.clan-evaluator;
  inherit (config.lib.clan-destiny.ci.deploy-agent) publicKeyOf;
  inherit (config.lib.clan-destiny) usergroups;
  inherit (config.networking) hostName;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  user = "clan-signer-store";

  # The request of the signer cannot change these arguments. The program
  # compares `SSH_ORIGINAL_COMMAND` word for word.
  forcedCommand = lib.concatStringsSep " " [
    "${cfg.package}/bin/clan-destiny-signer-store"
    "--records-dir ${cfgEvaluator.recordsDir}"
    "--nix-daemon ${config.nix.package}/bin/nix-daemon"
  ];

  # An `ssh-ng` session needs no pty and no forwarding, so `restrict` is
  # correct.
  authorizedKeyLine = "restrict,command=\"${forcedCommand}\" ${publicKeyOf generators.signerBuildHostKey}";

  # The account that the remote-builder service makes a trusted user on its
  # servers (`userName` in `library/nix/clanServices/remote-builder/default.nix`).
  # The service does not export the name.
  remoteBuilderUser = "nix-builder";

  # The clients of the remote-builder instances that this host serves. Each
  # client has a key to `remoteBuilderUser`, so it is a trusted user of this
  # store by proxy.
  remoteBuilderClients = lib.unique (
    lib.concatLists (
      lib.mapAttrsToList (
        _: roles:
        if
          lib.elem hostName (
            inventory.machinesOf {
              inherit roles;
              roleName = "server";
            }
          )
        then
          inventory.machinesOf {
            inherit roles;
            roleName = "client";
          }
        else
          [ ]
      ) (inventory.instancesOf { moduleName = "remote-builder"; })
    )
  );

  nonAdminClients = lib.filter (machine: !(ownership.isAdminClass machine)) remoteBuilderClients;

  # Every other entry, a group entry such as `@wheel` too, can choose what
  # the admin key signs.
  trustedUsers = config.nix.settings.trusted-users;
  untrustworthy = lib.filter (
    entry: !(entry == "root" || (entry == remoteBuilderUser && nonAdminClients == [ ]))
  ) trustedUsers;
in
{
  options.clan-destiny.ci.clan-signer-store = {
    enable = lib.mkEnableOption ''
      the account that the signer uses to reach the nix store and the
      evaluation records of this build host
    '';

    package = lib.mkOption {
      description = ''
        The package of the forced command. It is the signer package. The half
        that runs here does not read the policy table.
      '';
      type = lib.types.package;
      default = destiny-core'.buildbot-signer;
      defaultText = lib.literalMD "the signer package from destiny-core";
    };
  };

  config = lib.mkMerge [
    {
      # The signer module reads the account name.
      lib.clan-destiny.ci.clan-signer-store = {
        inherit user;
      };
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = config.clan-destiny.ci.clan-evaluator.enable;
          message = ''
            clan-destiny.ci.clan-signer-store: the evaluator does not run on
            this host, so there is no record here for the signer to read and
            every signature would be refused for a record that is not there.
            Enable the store account on the host that evaluates.
          '';
        }
        {
          assertion = untrustworthy == [ ];
          message = ''
            clan-destiny.ci.clan-signer-store: ${lib.concatStringsSep ", " untrustworthy}
            ${if lib.length untrustworthy == 1 then "is a trusted user" else "are trusted users"}
            of this host's nix daemon. The signer signs the hash this store
            reports for a path, and a trusted user can put any bytes at any
            path, so each of them can have the admin key sign a closure of
            their choosing for every shared machine.${
              lib.optionalString (lib.elem remoteBuilderUser untrustworthy) (
                " ${remoteBuilderUser} is the remote-builder account, and these"
                + " of its clients are not the administrator's: "
                + lib.concatStringsSep ", " nonAdminClients
                + ". Remove them from the remote-builder instance, or move the"
                + " remote-builder server role off the build host."
              )
            }
          '';
        }
      ];

      # Without this, the daemon refuses every `ssh-ng` session. Do not use
      # `trusted-users`: the daemon treats a trusted user as root.
      nix.settings.allowed-users = [ user ];

      users = {
        groups.${user}.gid = lib.mkForce usergroups.users.${user}.gid;
        users.${user} = {
          uid = lib.mkForce usergroups.users.${user}.uid;
          group = user;
          # This group can read the evaluation records.
          extraGroups = [ cfgEvaluator.recordsGroup ];
          isSystemUser = true;
          # sshd runs a forced command through the shell of the account, and
          # the default shell refuses every session.
          shell = pkgs.bash;
          openssh.authorizedKeys.keys = [ authorizedKeyLine ];
        };
      };
    })
  ];
}
