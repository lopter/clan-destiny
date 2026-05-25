{ config, lib, ... }:
let
  inherit (config.lib.clan-destiny) typed-tags;
  cfg = config.clan-destiny.print-server;
in
{
  options.clan-destiny.print-server = {
    enable = lib.mkEnableOption "CUPS print server";

    drivers = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression "[ pkgs.cnijfilter2 ]";
      description = ''
        CUPS driver packages to install. Forwarded to
        `services.printing.drivers`. Unfree drivers must additionally be
        allow-listed in `clan-destiny.nixpkgs.unfreePredicates`.
      '';
    };

    allowFrom = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = [ "192.168.0.0/24" "::ffff:192.168.0.0/120" ];
      description = ''
        Address ranges allowed to print and access the CUPS admin interface,
        in addition to localhost. Passed through to cupsd's `Allow` directive.

        Note: cupsd listens on `*:631` (dual-stack) and IPv4 clients arrive as
        IPv4-mapped IPv6 (`::ffff:<v4>`). CUPS' `Allow` does not match across
        address families, so any IPv4 CIDR you list here should be paired with
        its IPv6-mapped form (`::ffff:A.B.C.D/(96 + prefix)`) — otherwise IPv4
        clients will get `Forbidden`.
      '';
    };

    interfaces = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = lib.literalExpression
        "config.clan-destiny.typed-tags.interfacesByRole.lan";
      description = ''
        Interfaces on which the firewall opens TCP 631 (IPP). Concatenate
        multiple `interfacesByRole` lists with `++` if you want several
        roles. Other interfaces remain firewalled even though cupsd listens
        on `*:631`.
      '';
    };

    serverAliases = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = [ "printer.example.com" "printer.local" ];
      description = ''
        Hostnames (or `*` for "any") added to cupsd's `ServerAlias` directive.
        CUPS 2.4 rejects HTTP requests whose `Host:` header is not
        `localhost`, the system hostname, or one of these aliases (a
        DNS-rebinding defense), returning `403 Forbidden`. List every name
        clients may use to reach the admin UI.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.printing = {
      enable = true;
      inherit (cfg) drivers;
      # Run cupsd continuously so its mDNS advertisement stays live; with
      # socket activation cupsd sleeps after boot and clients can't discover
      # the printer until something pokes the daemon first.
      startWhenNeeded = false;
      listenAddresses = [ "*:631" ];
      allowFrom = [ "localhost" ] ++ cfg.allowFrom;
      browsing = true;
      defaultShared = true;
      openFirewall = false;
      extraConf = ''
        # Keep new queues enabled across transient backend failures (printer
        # off, USB unplugged, etc.); default `stop-printer` would disable the
        # queue and require a manual `cupsenable <name>` to recover.
        ErrorPolicy retry-current-job
      ''
      + lib.optionalString (cfg.serverAliases != [ ]) ''
        ServerAlias ${lib.concatStringsSep " " cfg.serverAliases}
      '';
    };

    services.avahi.publish.userServices = true;

    networking.firewall.interfaces = typed-tags.repeatForInterfaces {
      allowedTCPPorts = [ 631 ];
    } cfg.interfaces;
  };
}
