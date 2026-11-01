# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, ... }:
let
  cfg = config.clan-destiny.typed-tags;
in
{
  options.clan-destiny.typed-tags.knownHosts = lib.mkOption {
    description = ''
      Static registry of hosts we manage and some metadata about them.
    '';
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          hostNames = lib.mkOption {
            description = "Like `program.ssh.hostNames`.";
            type = lib.types.listOf lib.types.nonEmptyStr;
          };
          sshPubKey = lib.mkOption {
            description = "For OpenSSH.";
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
          };
          endPoint = lib.mkOption {
            description = "The IP address or hostname to connect to over SSH.";
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
          };
          macAddresses = lib.mkOption {
            description = ''
              The hardware addresses of the wired interfaces of this host, for
              wake-on-LAN.
            '';
            type = lib.types.listOf lib.types.nonEmptyStr;
            default = [ ];
          };
          hostKeyCheck = lib.mkOption {
            description = "How do we want to check the host's key over SSH.";
            type = lib.types.enum [
              "NONE"
              "STRICT"
            ];
            default = "STRICT";
          };
          tailscale = lib.mkOption {
            description = ''
              Tailscale-related metadata for this host. Consumed by
              `clan-destiny tailscale apply-tags`.
            '';
            type = lib.types.submodule {
              options = {
                tags = lib.mkOption {
                  description = ''
                    Tailscale tags to apply to the machine using `toolbelt
                    tailscale apply-tags`. The `tag:` prefix is added by the
                    toolbelt; do not include it.
                  '';
                  type = with lib.types; listOf nonEmptyStr; # TODO: use strMatching
                  default = [ ];
                };
              };
            };
            default = { };
          };
        };
      }
    );
    default = { };
  };
  options.clan-destiny.typed-tags.knownSshKeys = lib.mkOption {
    type = lib.types.attrsOf lib.types.nonEmptyStr;
    description = ''
      Known SSH Keys that can be referenced through the configuration.
    '';
    default = { };
  };
  options.clan-destiny.typed-tags.interfaceRoles = lib.mkOption {
    description = ''
      A list of roles you can use to categorize your network interfaces.
    '';
    example = [
      "lan"
      "wan"
      "tailnet-foo-bar"
    ];
    type = lib.types.listOf lib.types.nonEmptyStr;
    default = [ ];
  };
  options.clan-destiny.typed-tags.addrsByInterface = lib.mkOption {
    description = ''
      Known static addresses by interface name. If we start to need that
      information across hosts we may need to keep it as a true flake lib
      attribute on `destiny-config`, or figure some other solution.
    '';
    type = with lib.types; attrsOf (listOf (submodule {
      options = {
        v4 = lib.mkOption {
          description = "IPv4 address";
          type = nullOr nonEmptyStr;
        };
        v6 = lib.mkOption {
          description = "IPv6 address";
          type = nullOr nonEmptyStr;
        };
      };
    }));
    default = { };
  };
  options.clan-destiny.typed-tags.interfacesByRole =
    let
      option =
        role:
        lib.mkOption {
          description = ''
            The list of network interfaces attached to the role "${role}".
          '';
          type = lib.types.listOf lib.types.nonEmptyStr;
          default = [ ];
        };
      mkPair = role: {
        name = role;
        value = option role;
      };
    in
    builtins.listToAttrs (map mkPair cfg.interfaceRoles);

  config.lib.clan-destiny.typed-tags.repeatForInterfaces =
    interfaceCfg: interfacesLists:
    let
      mkPair = ifname: {
        name = ifname;
        value = interfaceCfg;
      };
    in
    builtins.listToAttrs (map mkPair (lib.flatten interfacesLists));

  config.assertions = [
    {
      assertion =
        let
          knownInterfaces = lib.flatten (builtins.attrValues cfg.interfacesByRole);
        in
        builtins.all (lib.flip builtins.elem knownInterfaces) (builtins.attrNames cfg.addrsByInterface);
      message = ''
        An interface in `clan-destiny.typed-tags.addrsByInterface` could not be
        found in `interfacesByRole`.
      '';
    }
  ];
}

# {
#   config.clan.core.vars.generators.typed-tags = {
#     files.ssh-public-key = {
#       deploy = false;
#       secret = false;
#     };
#     prompts.ssh-public-key = {
#       persist = true;
#       description = ''
#         The SSH public key of the host. Get it with:
#
#         ```sh
#         clan secrets get <machine>-ssh.id_ed25519 | ssh-keygen -y -f /dev/stdin
#         ```
#       '';
#     };
#   };
# }
