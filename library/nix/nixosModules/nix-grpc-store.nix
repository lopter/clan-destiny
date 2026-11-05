# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The nix-grpc-store link that copies closures from the build host to the
# cache hosts: the client on the sender, the daemon on a receiver, and their
# certificate authority.
#
# Both ends are in one module, because the common name of the client
# certificate is what the access rule of the receiver matches.
#
# The link runs on the tailnet, so TLS is not for encryption. Without an access
# rule, the daemon gives the `write` role to every authenticated peer. The
# access rule limits that role to the build host. An access rule needs a
# client authority, so the link uses mutual TLS. The authority is separate from
# the other authorities of the clan, because anything it signs can match a
# rule.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan-destiny.nix-grpc-store;
  inherit (config.lib.clan-destiny) ports typed-tags;
  inherit (config.clan-destiny.typed-tags) interfacesByRole;

  commonGeneratorName = "clan-destiny-nix-grpc-store-common";
  certGeneratorName = "clan-destiny-nix-grpc-store";

  commonVars = config.clan.core.vars.generators.${commonGeneratorName};
  certVars = config.clan.core.vars.generators.${certGeneratorName};

  inhibitUnit = "nix-grpc-daemon-inhibit-sleep";
in
{
  options.clan-destiny.nix-grpc-store = {
    certificateOwner = lib.mkOption {
      description = ''
        The account that reads the private key of this host: the build
        account on the sender, and `nix-grpc-daemon` on a receiver.
      '';
      type = lib.types.nonEmptyStr;
    };

    interfaceRole = lib.mkOption {
      description = ''
        The typed-tags interface role of the tailnet. The listener binds every
        address, and the firewall opens the port on the interfaces of this
        role only. A socket unit that binds the tailnet address fails when it
        starts before the tailnet.
      '';
      type = lib.types.nonEmptyStr;
    };

    client = {
      enable = lib.mkEnableOption ''
        the `grpc://` store scheme on this host, which the build host uses to
        copy a signed closure
      '';
      units = lib.mkOption {
        description = ''
          The units whose environment gives the client certificate of this
          host. The store throws when one of the two variables is missing.
        '';
        type = with lib.types; listOf nonEmptyStr;
        default = lib.optional config.clan-destiny.ci.buildbot-worker.enable "buildbot-worker";
        defaultText = lib.literalMD "the build worker, when this host runs one";
      };
    };

    receiver = {
      enable = lib.mkEnableOption ''
        the copy listener on this host, which a cache host uses to receive a
        closure
      '';
      clientCommonName = lib.mkOption {
        description = ''
          The common name pattern that gets the `write` role. The first rule
          that matches applies, and no match denies. At the `write` role the
          daemon checks signatures and refuses repair.
        '';
        type = lib.types.nonEmptyStr;
        default = "buildbot-worker";
      };
      idleTimeoutSec = lib.mkOption {
        description = ''
          How long the daemon stays up with no call in progress. Make it longer
          than the longest gap between two calls of one client session.
        '';
        type = lib.types.ints.positive;
        default = 300;
      };
      inhibitSleep = lib.mkOption {
        description = ''
          Hold a logind block inhibitor while the daemon runs. With the idle
          timeout, this keeps the host awake while the daemon has work.
        '';
        type = lib.types.bool;
        default = false;
      };
    };
  };

  config = lib.mkMerge [
    {
      lib.clan-destiny.nix-grpc-store.caCertPath = commonVars.files.tlsCaCert.path;
    }

    (lib.mkIf (cfg.client.enable || cfg.receiver.enable) {
      clan.core.vars.generators = {
        # The toolbelt writes these files, so the generators have hidden
        # persisted prompts and no script.
        ${commonGeneratorName} = {
          share = true;
          files.tlsCaCert.secret = false;
          prompts.tlsCaCert = {
            persist = true;
            type = "multiline";
            description = "The nix-grpc-store certificate authority certificate (PEM).";
          };
        };
        ${certGeneratorName} = {
          files.tlsCert.secret = false;
          files.tlsKey = {
            owner = cfg.certificateOwner;
            mode = "0400";
          };
          prompts.tlsCert = {
            persist = true;
            type = "multiline";
            description = "This host's nix-grpc-store certificate (PEM, ECDSA P-256).";
          };
          prompts.tlsKey = {
            persist = true;
            type = "multiline";
            description = "This host's nix-grpc-store private key (PEM).";
          };
        };
      };
    })

    (lib.mkIf cfg.client.enable {
      programs.nix-grpc-store = {
        enable = true;
        # Do not pin the package. The default follows `nix.package`, and the
        # dispatcher only warns, and registers no scheme, when the nix versions
        # do not match.
        daemonEgressPorts = [ ports.nixGrpc ];
      };

      systemd.services = lib.genAttrs cfg.client.units (_unit: {
        environment = {
          NIX_GRPC_CLIENT_CERT = certVars.files.tlsCert.path;
          NIX_GRPC_CLIENT_KEY = certVars.files.tlsKey.path;
        };
      });

      # The store URI is sent by the master to the worker (aka clients of
      # nix-grpc-store), since nothing on the client refers this path the nix
      # reference scanner cannot pick it up and we need an explicit dependency:
      system.extraDependencies = [ commonVars.files.tlsCaCert.path ];
    })

    (lib.mkIf cfg.receiver.enable {
      services.nix-grpc-daemon = {
        enable = true;
        listen = "[::]:${toString ports.nixGrpc}";
        # Do not use the default roles. The `builder` role adds the daemon
        # account to `trusted-users`, and it lets a `write` client build on
        # this host. Upstream refuses an empty list, so keep `scheduler` only.
        # Without a builder, the scheduler cannot start a build.
        roles = [ "scheduler" ];
        idleTimeout = cfg.receiver.idleTimeoutSec;
        tls = {
          certFile = certVars.files.tlsCert.path;
          keyFile = certVars.files.tlsKey.path;
          clientCaFile = commonVars.files.tlsCaCert.path;
        };
        accessRules = [
          {
            cn = cfg.receiver.clientCommonName;
            role = "write";
          }
        ];
        # Keep this false. True adds the daemon account to `trusted-users`.
        # Without an access rule, true also gives the `trusted` role to every
        # authenticated client.
        trustClients = false;
      };

      networking.firewall.interfaces = typed-tags.repeatForInterfaces {
        allowedTCPPorts = [ ports.nixGrpc ];
      } [ interfacesByRole.${cfg.interfaceRole} ];

      # A separate unit holds the lock. If `systemd-inhibit` wrapped the
      # daemon, it would become the main process of the unit, and the
      # readiness and watchdog messages of the daemon would come from another
      # process. This unit runs as root, so the daemon account needs no grant.
      systemd.services.${inhibitUnit} = lib.mkIf cfg.receiver.inhibitSleep {
        description = "Keep this host awake while the nix-grpc-store daemon has work";
        bindsTo = [ "nix-grpc-daemon.service" ];
        after = [ "nix-grpc-daemon.service" ];
        wantedBy = [ "nix-grpc-daemon.service" ];
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            "${pkgs.systemd}/bin/systemd-inhibit"
            "--what=sleep"
            "--who=nix-grpc-store"
            "--why=remote-nix-store"
            "--mode=block"
            "${pkgs.coreutils}/bin/sleep"
            "infinity"
          ];
        };
      };
    })
  ];
}
