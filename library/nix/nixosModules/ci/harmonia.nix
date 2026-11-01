# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The zone cache, and the garbage collection settings that are its retention
# policy.
#
# harmonia serves the live store of the receiver, so a path that the collector
# deletes is lost from the cache. A copied closure has no root when the copy
# ends. The roots of the deploy agent are what keep it.
#
# The collector deletes paths only when the filesystem of the store is short
# of free space.
#
# The cache has no signing key. The paths keep the signatures of the signer,
# so the signer stays the only signing authority of the clan.
{
  config,
  lib,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.harmonia;
  cfgDeployAgent = config.clan-destiny.ci.deploy-agent;
  ownership = self.lib.ci.ownership;
  inherit (config.networking) domain hostName;

  # Do not put the socket in `/run/harmonia`. That directory is the
  # `RuntimeDirectory` of the service, and systemd removes it when the service
  # stops or restarts. The socket unit would then listen on a path that does
  # not exist.
  socketPath = "/run/harmonia-cache.sock";
  cfgHarmoniaCache = config.services.harmonia-dev.cache;
  nginxGroup = config.services.nginx.group;
in
{
  options.clan-destiny.ci.harmonia = {
    enable = lib.mkEnableOption "the zone cache on this host";

    urlByReceiver = lib.mkOption {
      description = ''
        The cache URL of each receiver, keyed by the machine name of the
        receiver. Use plain HTTP on the tailnet: a client checks the
        signatures, not a certificate. Every machine reads this value, so set
        it on the whole fleet.
      '';
      type = with lib.types; attrsOf nonEmptyStr;
      default = { };
    };

    serverName = lib.mkOption {
      description = ''
        The name of this cache. The name carries the zone and not the host,
        so the substituters do not change when the cache moves to another host
        of the zone.
      '';
      type = lib.types.nonEmptyStr;
      default = "build-cache-${ownership.zoneOf hostName}.${domain}";
      defaultText = lib.literalMD "`build-cache-<zone>.<domain>`";
    };

    listenAddresses = lib.mkOption {
      description = "The addresses of the cache, which are the tailnet addresses of this host.";
      type = with lib.types; listOf nonEmptyStr;
    };

    gc = {
      keepRecent = lib.mkOption {
        description = ''
          Keep the store paths that were registered within this period. A copy
          keeps the registration time of the first store, so this protects
          only the paths that this host substituted for itself. The roots of
          the deploy agent protect the copied closures.
        '';
        type = lib.types.nonEmptyStr;
        default = "1d";
      };
      deleteOlderThan = lib.mkOption {
        description = "Delete the profile generations that are older than this.";
        type = lib.types.nonEmptyStr;
        default = "31d";
      };
      dates = lib.mkOption {
        description = "When a collection runs.";
        type = with lib.types; either singleLineStr (listOf str);
        default = "03:15";
      };

      ensureFree = lib.mkOption {
        description = ''
          The free space that a collection restores on the filesystem of the
          store. When this much space is already free, a collection deletes
          only old profile generations. A receiver with a full store stops
          serving its zone.

          Use a percentage, because the hosts have different disks.
        '';
        type = with lib.types; nullOr nonEmptyStr;
        default = "15%";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfgHarmoniaCache.signKeyPaths == [ ]
          && cfgHarmoniaCache.signKeyPath == null
          && !(cfgHarmoniaCache.settings ? sign_key_path)
          && !(cfgHarmoniaCache.settings ? sign_key_paths);
        message = ''
          clan-destiny.ci.harmonia: the zone cache on ${hostName} has a signing
          key. It serves the signatures the closures already carry and must sign
          nothing itself: remove `services.harmonia-dev.cache.signKeyPaths`,
          `signKeyPath` and any `sign_key_path(s)` in its settings.
        '';
      }
      {
        assertion = cfg.urlByReceiver ? ${hostName};
        message = ''
          clan-destiny.ci.harmonia: this host serves a zone cache but names no URL
          for itself in `clan-destiny.ci.harmonia.urlByReceiver`, so the machines
          of its zone would have no substituter and the deploy agent would
          refuse a path it had built before it was deployed to. Add an entry
          for ${hostName}.
        '';
      }
    ];

    clan-destiny.nginx.enable = true;

    services.harmonia-dev.cache = {
      enable = true;
      # The upstream module makes the `ListenStream` of the socket unit from
      # this value. The service gets the socket from systemd.
      settings.bind = "unix:${socketPath}";
    };

    # systemd creates the socket as root, so the mode of the socket controls
    # the local access to the cache.
    systemd.sockets.harmonia-dev.socketConfig = {
      SocketMode = "0660";
      SocketGroup = nginxGroup;
    };

    services.harmonia-dev.gc = {
      enable = true;
      automatic = true;
      inherit (cfg.gc)
        dates
        deleteOlderThan
        ensureFree
        keepRecent
        ;
      # The collector already reads the `gcroots` of the store. This entry is
      # for a `gcRootsDir` outside of it.
      gcRootsDirs = [ cfgDeployAgent.gcRootsDir ];
    };

    # Two collectors would race.
    nix.gc.automatic = false;

    services.nginx.virtualHosts.${cfg.serverName} = {
      listen = map (addr: {
        inherit addr;
        port = 80;
      }) cfg.listenAddresses;
      locations."/" = {
        proxyPass = "http://unix:${socketPath}";
        extraConfig = ''
          # harmonia compresses as a transfer encoding, so send the
          # `Accept-Encoding` of the client unchanged, and do not compress
          # again.
          proxy_set_header Accept-Encoding $http_accept_encoding;
          gzip off;

          # harmonia makes the archives on demand. Buffering would keep the
          # client waiting for the whole archive.
          proxy_buffering off;
        '';
      };
    };
  };
}
