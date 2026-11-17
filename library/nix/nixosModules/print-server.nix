# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, ... }:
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
      example = [ "192.168.0.0/24" "[2001:db8::]/64" ];
      description = ''
        Address ranges allowed to print and access the CUPS admin interface,
        in addition to localhost. Passed through to cupsd's `Allow` directive.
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

    printers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Human-readable description of the queue.";
          };
          location = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Human-readable location of the printer.";
          };
          deviceUri = lib.mkOption {
            type = lib.types.nonEmptyStr;
            example = "usb://Vendor/Model?serial=0123456";
            description = "CUPS device URI of the printer, see `lpinfo -v`.";
          };
          model = lib.mkOption {
            type = lib.types.nonEmptyStr;
            example = "drv:///sample.drv/generic.ppd";
            description = "PPD or driver of the queue, see `lpinfo -m`.";
          };
        };
      });
      default = { };
      description = ''
        CUPS queues to create, keyed by queue name. Forwarded to
        `hardware.printers.ensurePrinters`.

        Unlike that list, this attribute set merges per queue: one module can
        declare a queue and another can complete it, e.g. a private
        repository that sets the `deviceUri`, which carries the serial number
        of a USB printer.
      '';
    };

    windowsClients = {
      enable = lib.mkEnableOption ''
        SMB printer-share + WSD host discovery so Windows hosts can find
        and use the printer through the standard "Add a printer" wizard,
        without having to type an IPP URL manually. Modern Windows uses
        its built-in IPP Class Driver, so no server-side driver hosting
        (i.e. no `[print$]` share) is needed
      '';

      workgroup = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "WORKGROUP";
        description = "Windows workgroup name advertised via SMB / NetBIOS.";
      };

      printers = lib.mkOption {
        type = lib.types.listOf lib.types.nonEmptyStr;
        default = [ ];
        example = [ "iP110" ];
        description = ''
          CUPS queue names to expose as Windows SMB shares. Each name in
          the list becomes a `\\<host>\<name>` printer share routed through
          CUPS. List explicitly rather than relying on Samba's `[printers]`
          auto-enumeration because samba 4.23 in nixpkgs ships without the
          smbd-side CUPS enumeration code (only rpcd_spoolss has libcups
          linked), so the catch-all stanza never iterates the CUPS queue
          list at SMB-browse time.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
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
        # cups-browsed discovers remote printers and creates local queues for
        # them, which only a client needs. nixpkgs enables it whenever avahi is
        # enabled, and on a server it is attack surface and nothing else: it
        # was the entry point of the 2024 CUPS remote code execution chain
        # (CVE-2024-47176). cupsd advertises its own queues over DNS-SD
        # without it.
        browsed.enable = false;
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

      hardware.printers.ensurePrinters = lib.mapAttrsToList (name: printer: {
        inherit name;
        inherit (printer) description location deviceUri model;
      }) cfg.printers;

      services.avahi.settings.publish = {
        disable-user-service-publishing = false;
        publish-addresses = true;
      };

      networking.firewall.interfaces = typed-tags.repeatForInterfaces {
        allowedTCPPorts = [ 631 ];
      } cfg.interfaces;
    }

    (lib.mkIf cfg.windowsClients.enable {
      services.samba = {
        enable = true;
        # nixpkgs builds samba with enablePrinting = false by default; the
        # stock package rejects `printing = cups` in smb.conf with
        # `Ignoring invalid value 'cups'`. `enablePrinting = true` alone
        # isn't enough though — samba's WAF only enables its CUPS module
        # when `cups-config` is on PATH at build time, and nixpkgs only
        # forwards `cups` (main output, no cups-config); cups-config lives
        # in `cups.dev`. Add it to nativeBuildInputs so WAF finds it.
        package = (pkgs.samba.override { enablePrinting = true; }).overrideAttrs (old: {
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.cups.dev ];
        });
        openFirewall = false;          # opened per-interface below
        nmbd.enable = true;            # NetBIOS name resolution (legacy)
        winbindd.enable = false;       # no AD / no winbind needed
        settings = lib.mkMerge [
          {
            global = {
              workgroup = cfg.windowsClients.workgroup;
              "server string" = "%h CUPS print server";
              security = "user";
              # Unknown users → guest, no password prompt — printing is open
              # to anyone who already cleared the firewall + hosts allow ACL.
              "map to guest" = "bad user";
              "guest account" = "nobody";
              "hosts allow" = lib.concatStringsSep " " (
                [ "127." "::1" ] ++ cfg.allowFrom
              );
              "hosts deny" = "0.0.0.0/0";
              # Hand off spooling to CUPS. `printcap name = cups` is here
              # so spoolss RPC queries (which Windows uses internally) can
              # match share-name to CUPS queue; smbd's own enumeration of
              # `[printers]` is dead code in this build, so we declare each
              # share explicitly below.
              printing = "cups";
              "printcap name" = "cups";
              "load printers" = "no";
              "disable spoolss" = "no";
              # The host itself doesn't advertise file shares.
              browseable = "no";
            };
          }
          # One explicit share per CUPS queue. Each maps to that queue via
          # `printer name = <queue>`; `printable = yes` makes Samba route
          # writes through the print spooler.
          (lib.listToAttrs (map (queue: lib.nameValuePair queue {
            comment = "CUPS queue ${queue}";
            path = "/var/spool/samba";
            "printer name" = queue;
            printable = "yes";
            "guest ok" = "yes";
            browseable = "yes";
            # Windows 10 1809+ / 11 use the built-in Microsoft IPP Class
            # Driver — no server-side driver upload needed.
            "use client driver" = "yes";
          }) cfg.windowsClients.printers))
        ];
      };

      systemd.tmpfiles.rules = [
        "d /var/spool/samba 1777 root root - -"
      ];

      # Advertise the host over WSD so it appears in Win10/11 Network browser;
      # once it does, Windows enumerates the printer share via SMB.
      services.samba-wsdd = {
        enable = true;
        workgroup = cfg.windowsClients.workgroup;
        openFirewall = false;
      };

      # SMB (139/445 TCP, 137/138 UDP) + WSD (5357 TCP, 3702 UDP) only on
      # the LAN interfaces. List merges with the cupsd port set above.
      networking.firewall.interfaces = typed-tags.repeatForInterfaces {
        allowedTCPPorts = [ 139 445 5357 ];
        allowedUDPPorts = [ 137 138 3702 ];
      } cfg.interfaces;
    })
  ]);
}
