# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Let an AI agent session log in as root with a short-lived certificate that
# the operator approved. `clan-destiny ai-agents ssh-ca` provisions the CA in
# OpenBao and issues the certificates; this module is the three machine sides:
#
# - `host`: root accepts a certificate of the CA, only when the certificate
#   names this machine;
# - `unifi-router`: root on the UniFi gateway that this machine reconciles accepts
#   a certificate of the CA, only when the certificate names the gateway, and
#   this machine carries the connection to it;
# - `requester`: a workstation holds the AppRole credential that can ask for
#   a certificate, readable by the user that runs the agent session.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.lib.clan-destiny) usergroups;

  cfg = config.clan-destiny.ai-agents.ssh-ca;
  udm = config.clan-destiny.udm-reconcile;

  machineName = config.clan.core.settings.machine.name;
  generators = config.clan.core.vars.generators;
  caPublicKey = generators.clan-destiny-ai-agents-ssh-ca.files."ssh-public-key";
  requesterVars = generators.clan-destiny-ai-agents-ssh-ca-requester;

  proxyUser = "udm-ssh-proxy";
  routerPrincipal = "root@${cfg.unifi-router.name}";
  # A certificate lists its principals with commas, and sshd reads the
  # options of a key up to the first space outside quotes.
  nameType = lib.types.strMatching "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?";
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
    unifi-router = {
      enable = lib.mkEnableOption ''
        root logins on the UniFi gateway that this machine reconciles
        (`clan-destiny.udm-reconcile`), with a certificate of the AI agents
        SSH CA that names the gateway. This machine carries the connection:
        the user `${proxyUser}` accepts the same certificate, and can only
        open a connection to the SSH port of the gateway.

        A certificate gives root on the gateway, and so the traffic of every
        machine behind it
      '';
      name = lib.mkOption {
        type = nameType;
        example = "ucg-aaa-one";
        description = ''
          The name of the gateway in a certificate: its principal is
          `root@<name>`. It must not be the name of a machine of the clan.
        '';
      };
    };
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

    })

    (lib.mkIf (cfg.host.enable || cfg.unifi-router.enable) {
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
    # machine that enables `host` or `unifi-router` does not evaluate before that
    # run.
    (lib.mkIf ((cfg.host.enable || cfg.unifi-router.enable) && caPublicKey.exists) {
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
    })

    (lib.mkIf (cfg.host.enable && caPublicKey.exists) {
      # The principals option scopes the CA to this machine: sshd accepts a
      # certificate only when it lists this exact principal. The CA is not in
      # TrustedUserCAKeys, where the principal `root` would be enough.
      users.users.root.openssh.authorizedKeys.keys = [
        ''cert-authority,principals="root@${machineName}" ${lib.trim caPublicKey.value}''
      ];
    })

    (lib.mkIf cfg.unifi-router.enable {
      assertions = [
        {
          assertion = udm.enable && udm.user == "root";
          message = ''
            clan-destiny.ai-agents.ssh-ca.unifi-router.enable: this machine must
            reconcile the gateway as root (clan-destiny.udm-reconcile.enable,
            and clan-destiny.udm-reconcile.user set to "root"). The reconcile
            puts the key of the CA in the authorized keys of its SSH user.
          '';
        }
        {
          assertion = cfg.unifi-router.name != machineName;
          message = ''
            clan-destiny.ai-agents.ssh-ca.unifi-router.name: "${cfg.unifi-router.name}"
            is the name of this machine. A certificate for the machine would
            also be a certificate for the gateway.
          '';
        }
        {
          assertion = !udm.enable || builtins.match "[A-Za-z0-9.:-]+" udm.targetHost != null;
          message = ''
            clan-destiny.ai-agents.ssh-ca.unifi-router.enable: the value of
            clan-destiny.udm-reconcile.targetHost goes in a forced command,
            between quotes. It must be an address or a host name, with no
            space and no quote.
          '';
        }
      ];

      # Freeze uid/gid to match destiny-config/library/nix/usergroups.nix:
      users = with usergroups.users.${proxyUser}; {
        groups.${proxyUser}.gid = lib.mkForce gid;
        users.${proxyUser} = {
          uid = lib.mkForce uid;
          isSystemUser = true;
          group = proxyUser;
          # sshd runs a forced command with the shell of the user.
          shell = pkgs.bash;
        };
      };
    })

    # Without the reconcile there is no gateway address: the first assertion
    # above then fails, and this part must not hide it with its own error.
    (lib.mkIf (cfg.unifi-router.enable && udm.enable && caPublicKey.exists) {
      # On the gateway: the same line as on a machine, for the name of the
      # gateway.
      clan-destiny.udm-reconcile.authorizedKeys = [
        ''cert-authority,principals="${routerPrincipal}" ${lib.trim caPublicKey.value}''
      ];
      # On this machine: the certificate that names the gateway gets a pipe
      # to the SSH port of the gateway, and nothing else. `restrict` removes
      # the terminal and every forwarding, and sshd ignores the command that
      # the client asks for.
      users.users.${proxyUser}.openssh.authorizedKeys.keys = [
        ''cert-authority,principals="${routerPrincipal}",restrict,command="${lib.getExe pkgs.netcat} ${udm.targetHost} 22" ${lib.trim caPublicKey.value}''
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
