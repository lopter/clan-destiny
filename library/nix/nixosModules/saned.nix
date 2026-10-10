# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, ... }:
let
  inherit (config.lib.clan-destiny) typed-tags;
  cfg = config.clan-destiny.saned;
in
{
  options.clan-destiny.saned = {
    enable = lib.mkEnableOption "saned scanner-sharing daemon";

    allowFrom = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = [ "192.168.0.0/24" ];
      description = ''
        Address ranges allowed to connect to saned, in addition to
        localhost (which nixpkgs' services.saned always prepends). Each
        entry becomes a line in `/etc/sane.d/saned.conf`; see saned.conf(5)
        for the accepted syntax (hostnames, IPv4/IPv6 addresses, CIDR
        ranges; IPv6 addresses must be wrapped in `[ ]`).
      '';
    };

    interfaces = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = lib.literalExpression
        "config.clan-destiny.typed-tags.interfacesByRole.lan";
      description = ''
        Interfaces on which the firewall opens TCP 6566 (saned). saned
        listens on `0.0.0.0:6566` and `[::]:6566` (the IPv6 socket is
        bound v6-only), so other interfaces remain firewalled even though
        the daemon is listening on all addresses.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.sane.enable = true;

    services.saned = {
      enable = true;
      extraConfig = lib.concatStringsSep "\n" cfg.allowFrom;
    };

    networking.firewall.interfaces = typed-tags.repeatForInterfaces {
      allowedTCPPorts = [ 6566 ];
    } cfg.interfaces;
  };
}
