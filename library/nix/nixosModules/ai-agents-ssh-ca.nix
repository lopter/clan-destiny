# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Let an AI agent session log in as root with a short-lived certificate that
# the operator approved. `clan-destiny ai-agents ssh-ca` provisions the CA in
# OpenBao and issues the certificates; this module is the two machine sides:
#
# - `host`: root accepts a certificate of the CA, only when the certificate
#   names this machine;
# - `requester`: a workstation holds the AppRole credential that can ask for
#   a certificate, readable by the user that runs the agent session.
{
  config,
  lib,
  ...
}:
let
  cfg = config.clan-destiny.ai-agents.ssh-ca;

  machineName = config.clan.core.settings.machine.name;
  generators = config.clan.core.vars.generators;
  caPublicKey = generators.clan-destiny-ai-agents-ssh-ca.files."ssh-public-key";
  requesterVars = generators.clan-destiny-ai-agents-ssh-ca-requester;
in
{
  options.clan-destiny.ai-agents.ssh-ca = {
    host.enable = lib.mkEnableOption ''
      root logins on this machine with a certificate of the AI agents SSH CA
      that names this machine.

      A certificate gives everything root can reach from here. Leave this off
      on a machine from which root reaches the other machines or their
      secrets
    '';
    requester = {
      enable = lib.mkEnableOption ''
        the AppRole credential that
        `clan-destiny ai-agents ssh-ca request-cert` needs on this machine
      '';
      user = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = ''
          The user that runs the AI agent sessions. This user owns the
          AppRole credential.
        '';
      };
      sandboxRunPaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        readOnly = true;
        # Before the vars exist, clan-core gives a path outside /run, which
        # claude-sandbox refuses: the sandbox would not start.
        default =
          lib.optionals cfg.requester.enable [
            requesterVars.files.vaultRoleId.path
            requesterVars.files.vaultSecretId.path
          ]
          |> lib.filter (lib.hasPrefix "/run/");
        defaultText = lib.literalMD ''
          the paths of the two AppRole credential files, when `enable` is set
          and the vars exist
        '';
        description = ''
          The paths under /run that the sandbox of a session must bind, one
          for each line of CLAUDE_SANDBOX_RUN_PATHS.
        '';
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.host.enable {
      assertions = [
        {
          assertion = !config.clan-destiny.vault-server.enable;
          message = ''
            clan-destiny.ai-agents.ssh-ca.host.enable: this machine runs the
            OpenBao server. Root here reaches the storage of OpenBao, and so
            the CA that signs the certificates and every other secret in it.
          '';
        }
        {
          assertion = !cfg.requester.enable;
          message = ''
            clan-destiny.ai-agents.ssh-ca.host.enable: AI agent sessions run
            on this machine. A certificate for it lets a session leave its
            sandbox as root, on the machine where the operator approves.
          '';
        }
        {
          assertion =
            !(builtins.elem (config.services.openssh.settings.PermitRootLogin or "yes") [
              "no"
              "forced-commands-only"
            ]);
          message = ''
            clan-destiny.ai-agents.ssh-ca.host.enable: sshd must let root log
            in with a certificate and run a command (PermitRootLogin must not
            be "no" or "forced-commands-only").
          '';
        }
      ];

      clan.core.vars.generators.clan-destiny-ai-agents-ssh-ca = {
        share = true;
        files."ssh-public-key".secret = false;
        prompts."ssh-public-key" = {
          persist = true;
          type = "multiline";
          description = ''
            The public key of the AI agents SSH CA. Do not type it:
            `clan-destiny ai-agents ssh-ca init` sets it.
          '';
        };
      };
    })

    # The var does not exist until `init` has run. Without this guard, a
    # machine that enables `host` does not evaluate before that run.
    (lib.mkIf (cfg.host.enable && caPublicKey.exists) {
      assertions = [
        {
          assertion = lib.hasPrefix "ssh-ed25519 " caPublicKey.value;
          message = ''
            clan-destiny.ai-agents.ssh-ca: the var
            clan-destiny-ai-agents-ssh-ca/ssh-public-key is not an ed25519
            public key. `clan-destiny ai-agents ssh-ca init` sets it.
          '';
        }
      ];
      # The principals option scopes the CA to this machine: sshd accepts a
      # certificate only when it lists this exact principal. The CA is not in
      # TrustedUserCAKeys, where the principal `root` would be enough.
      users.users.root.openssh.authorizedKeys.keys = [
        ''cert-authority,principals="root@${machineName}" ${lib.trim caPublicKey.value}''
      ];
    })

    (lib.mkIf cfg.requester.enable {
      # request-cert reaches OpenBao with BAO_ADDR and BAO_CACERT.
      clan-destiny.vault-client.enable = true;

      clan.core.vars.generators.clan-destiny-ai-agents-ssh-ca-requester = {
        files.vaultRoleId.owner = cfg.requester.user;
        files.vaultSecretId.owner = cfg.requester.user;
        prompts.vaultRoleId = {
          persist = true;
          type = "hidden";
          description = "The OpenBao Role ID for the `ai-agents-${machineName}` AppRole.";
        };
        prompts.vaultSecretId = {
          persist = true;
          type = "hidden";
          description = "The OpenBao Secret ID for the `ai-agents-${machineName}` AppRole.";
        };
      };
    })
  ];
}
