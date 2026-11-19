# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.lib.clan-destiny) ports usergroups;

  cfg = config.clan-destiny.pihole-ftl;
  vars = config.clan.core.vars.generators.clan-destiny-pihole;

  lanInterfaces = config.clan-destiny.typed-tags.interfacesByRole.lan;
  # "" is what FTL reads as "auto-detect"; the assertion below reports the
  # real problem instead of letting `builtins.head` fail on an empty list.
  lanInterface = lib.optionalString (lanInterfaces != [ ]) (builtins.head lanInterfaces);
in
{
  options.clan-destiny.pihole-ftl = {
    enable = lib.mkEnableOption ''
      Run pihole-FTL as a recursive DNS resolver with Unbound bound to
      127.0.0.1:${toString ports.unbound} as the upstream. The API
      password is provisioned by a clan var generator and injected into
      pihole-FTL's environment so it is not written to pihole.toml.
    '';
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.length lanInterfaces == 1;
        message =
          "clan-destiny.pihole-ftl serves DNS on the one interface of the `lan` role, and "
          + "`clan-destiny.typed-tags.interfacesByRole.lan` holds "
          + "${toString (builtins.length lanInterfaces)} of them"
          + lib.optionalString (lanInterfaces != [ ]) " (${lib.concatStringsSep ", " lanInterfaces})"
          + ". pihole-FTL writes a single `interface=` line, so a second one cannot be served.";
      }
    ];

    services.pihole-ftl = {
      enable = true;
      openFirewallDNS = true;
      # mkDefault so a host that fronts the dashboard with nginx (binding the
      # webserver to loopback) can turn this off — opening the loopback port in
      # the firewall would be pointless there. See nsrv-sfo-jaguar.
      openFirewallWebserver = lib.mkDefault true;
      privacyLevel = 3; # anonymous
      settings = {
        dns.upstreams = [ "127.0.0.1#${toString ports.unbound}" ];
        # Answer on the LAN interface, whatever the source address is, and
        # leave who may reach it to the router.
        #
        # The default mode, LOCAL, writes `local-service` for dnsmasq and
        # takes a query only from a subnet this machine holds an address on,
        # which refuses a client that another VLAN routes here. ALL permits
        # any origin but writes `except-interface=nonexisting`, which answers
        # on every interface, a tailnet included. SINGLE permits any origin
        # on one named interface (pihole-FTL `src/config/config.c:564`,
        # `src/config/dnsmasq_config.c:541-543`), and dnsmasq adds the
        # loopback to that list by itself, so this machine keeps resolving
        # through `networking.nameservers` below.
        #
        # The name is required: FTL reads an empty `dns.interface` as
        # "auto-detect" and takes the interface of the default route
        # (`src/config/dnsmasq_config.c:521-528`), which an exit node on the
        # tailnet would move off the LAN.
        dns.listeningMode = "SINGLE";
        dns.interface = lanInterface;
        dns.cache.size = 1000;
        dns.cache.optimizer = -1;
        dns.queryLogging = false;
        ntp.ipv4.active = false;
        ntp.ipv6.active = false;
        ntp.sync.active = false;
        webserver.threads = 20;
        # Required by the nixpkgs module whenever `lists` is non-empty: the
        # `pihole-ftl-setup` oneshot uses an ephemeral CLI password to push
        # each adlist into gravity via the Web API.
        webserver.api.cli_pw = true;
        # Stop the embedded dnsmasq from serving /etc/hosts. NixOS adds
        # `127.0.0.2 <fqdn> <hostname>` to /etc/hosts so that `hostname -f`
        # works before DNS is up; without `no-hosts`, pi-hole would answer
        # queries for our own FQDN with 127.0.0.2 instead of the public IP.
        misc.dnsmasq_lines = [ "no-hosts" ];
      };
      lists = [
        {
          url = "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/pro.txt";
          type = "block";
          description = "hagezi Pro";
        }
        {
          url = "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.txt";
          type = "block";
          description = "hagezi Threat Intelligence Feed";
        }
      ];
    };

    # The admin dashboard lives in a separate nixpkgs package + module. It
    # owns `webserver.{domain,port,paths.*}` on pihole-ftl; we only set here
    # the bits outside its purview (threads, API options, etc.).
    services.pihole-web = {
      enable = true;
      hostName = lib.mkDefault "${config.networking.hostName}.${config.networking.domain}";
      # mkDefault so a host can move the dashboard off `:80` on every interface
      # (e.g. bind it to loopback and reverse-proxy it through nginx) when nginx
      # needs `:80` for another vhost on that host. See nsrv-sfo-jaguar.
      ports = lib.mkDefault [ 80 ];
    };

    # Inject FTLCONF_webserver_api_password=… via EnvironmentFile so the
    # secret is not written into the world-readable /etc/pihole/pihole.toml.
    # The generator emits the file in KEY=VALUE form directly.
    systemd.services.pihole-ftl.serviceConfig.EnvironmentFile = [
      vars.files.api-password.path
    ];

    # Order pihole-ftl-setup after unbound.service so the setup's curl can
    # resolve ftl.pi-hole.net via pi-hole → unbound. Without this, macvendor.db
    # download fails with "Could not resolve host". Upstream only orders
    # against network-online.target which isn't sufficient here.
    systemd.services.pihole-ftl-setup = {
      after = [ "unbound.service" ];
      requires = [ "unbound.service" ];
    };

    clan.core.vars.generators.clan-destiny-pihole = {
      files.api-password.owner = "pihole";
      prompts.api-password = {
        description = "The admin password for pi-hole's web API (leave empty for autogeneration)";
        type = "hidden";
        persist = true;
      };
      runtimeInputs = with pkgs; [
        coreutils
        gawk
        openssl
      ];
      script = ''
        trim() { awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print }'; }

        pw="$(trim < "$prompts/api-password")"
        if [ -z "$pw" ]; then
          pw="$(openssl -hex 32 | trim)"
        fi
        printf 'FTLCONF_webserver_api_password=%s\n' "$pw" > "$out/api-password"
      '';
    };

    services.unbound = {
      enable = true;
      settings.server.interface = [ "127.0.0.1" ];
    };
    networking.nameservers = [ "127.0.0.1" "::1" ];

    # Pi-hole owns port 53:
    services.resolved.enable = lib.mkForce false;

    # Freeze uid/gid to match destiny-config/library/nix/usergroups.nix:
    users =
      with usergroups.users.pihole;
      {
        groups.pihole.gid = lib.mkForce gid;
        users.pihole = {
          uid = lib.mkForce uid;
          isSystemUser = true;
          group = "pihole";
        };
      };
  };
}
