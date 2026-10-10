# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, self, ... }:
let
  inherit (self.inputs.destiny-config.lib) popAddresses ports usergroups;
  inherit (self.inputs.destiny-core.lib) zoneFromHostname;
  inherit (config.networking) hostName;

  cfg = config.clan-destiny.anki-sync-server;

  zone = zoneFromHostname hostName;
  ankiPortByUser = ports.anki.users;
  baseDirForUser = name: "/stash/home/${name}/anki";
in
{
  options.clan-destiny.anki-sync-server = {
    createUserSystemInstances = lib.mkOption {
      type = with lib.types; listOf (enum (builtins.attrNames usergroups.familyUsers));
      description = ''
        Run an Anki sync server, as a system unit, for each listed user. Each
        instance runs under the user's own identity, listens on loopback, and
        stores its data under `/stash/home/<user>/anki`.
      '';
      default = [ ];
    };
    domain = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = "The domain / HTTP virtual to be used for anki-sync-server.";
    };
    listenAddr = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        The per-user sync servers are reverse-proxied by nginx at the configured
        `domain`, bound to this address on port 80. Only the fly.io PoP (see
        popAddresses) is allowed to connect; the PoP terminates TLS.

        Bind a specific address rather than a wildcard: a wildcard `listen` would
        answer on every address on that port (LAN, tailnet, public) for any Host
        no more-specific server claims.
      '';
      example = lib.literalExpression ''
        let
          inherit (config.clan-destiny.typed-tags) addrsByInterface;
        in
          (builtins.head (addrsByInterface.tailscale0 or [ { v4 = "0.0.0.0"; } ])).v4;
      '';
    };
  };

  config = lib.mkIf (builtins.length cfg.createUserSystemInstances > 0) {
    assertions = lib.flip map cfg.createUserSystemInstances (name: {
      assertion = builtins.elem name config.clan-destiny.usergroups.createNormalUsers;
      message = ''
        clan-destiny.anki-sync-server: the account for `${name}' must be created
        on ${hostName} (add it to `clan-destiny.usergroups.createNormalUsers') so
        that its user, group and home directory exist for the
        anki-sync-server-${name} unit.
      '';
    });

    clan.core.vars.generators =
    let
      mkVarGeneratorForUser = name: {
        name = "clan-destiny-anki-account-${name}";
        value = {
          files.password = { };
          prompts.password = {
            description = "Anki sync-server password for ${name} (entered by the user in their Anki client). Leave empty to generate a random one.";
            type = "hidden";
            persist = true;
          };
          runtimeInputs = with pkgs; [
            coreutils
            gawk
            xkcdpass
          ];
          script = ''
            trim() {
              awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print }'
            }

            if [ -z "$(trim < "$prompts/password" | tee "$out/password")" ]; then
              xkcdpass --numwords 6 --count 1 | trim > "$out/password"
            fi
          '';
        };
      };
    in
      cfg.createUserSystemInstances
      |> (map mkVarGeneratorForUser)
      |> builtins.listToAttrs;

    clan-destiny.nginx.enable = true;

    systemd.services =
    let
      mkSystemdServiceForUser = name:
      let
        ankiVars = config.clan.core.vars.generators."clan-destiny-anki-account-${name}";
        ankiPort = ankiPortByUser.${name}
          or (throw "no port assigned for anki user '${name}' in destiny-config ports.anki.users");
        baseDir = baseDirForUser name;
      in
        lib.nameValuePair "anki-sync-server-${name}" {
          description = "Anki sync server for ${name}";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          environment = {
            SYNC_HOST = "127.0.0.1";
            SYNC_PORT = toString ankiPort;
            SYNC_BASE = baseDir;
          };
          serviceConfig = {
            ExecStart = pkgs.writeShellScript "anki-sync-server-${name}" ''
              set -euo pipefail
              password="$(cat "$CREDENTIALS_DIRECTORY/password")"
              export SYNC_USER1="${name}:$password"
              exec ${lib.getExe pkgs.anki-sync-server}
            '';
            LoadCredential = [ "password:${ankiVars.files.password.path}" ];
            Restart = "on-failure";
            RestartSec = "5s";

            User = name;
            Group = name;

            # Even though the service runs as the user, confine it to its base
            # directory: overlay an empty read-only tmpfs over the user's home
            # and bind just the Anki data directory back in read-write. A
            # compromise of the server therefore cannot reach the rest of the
            # user's home.
            TemporaryFileSystem = [ "/stash/home/${name}:ro" ];
            BindPaths = [ baseDir ];
            ReadWritePaths = [ baseDir ];

            ProtectSystem = "strict";
            # Defense-in-depth only: ProtectHome covers /home,/root,/run/user, not
            # /stash/home — the data-path confinement is the TemporaryFileSystem
            # overlay above.
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            NoNewPrivileges = true;
            RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
            RestrictNamespaces = true;
            LockPersonality = true;
            MemoryDenyWriteExecute = true;
            SystemCallArchitectures = "native";
            SystemCallFilter = [ "@system-service" ];
            CapabilityBoundingSet = [ "" ];
            AmbientCapabilities = [ "" ];
          };
        };
    in
      cfg.createUserSystemInstances
      |> (map mkSystemdServiceForUser)
      |> builtins.listToAttrs;

    systemd.tmpfiles.rules = lib.flip map cfg.createUserSystemInstances (name:
      "d ${baseDirForUser name} 0700 ${name} ${name} - -"
    );

    # A single virtual host, restricted to the PoP, routes each user to their
    # loopback instance by a `/<user>/` path prefix; the prefix is stripped
    # before proxying because the Anki server serves `/sync` and `/msync` at
    # its root and has no path-prefix option.
    services.nginx.virtualHosts.${cfg.domain} =
    let
      mkLocationsForUser = name:
      let
        ankiPort = ankiPortByUser.${name}
          or (throw "no port assigned for anki user '${name}' in destiny-config ports.anki.users");
        # The client MUST be configured with the trailing slash, otherwise its
        # URL normalization drops the prefix and the routing breaks.
        syncUrl = "https://${cfg.domain}/${name}/";
        landingPage = pkgs.writeTextDir "index.html" ''
          <!DOCTYPE html>
          <html lang="fr">
            <head>
              <meta charset="utf-8"/>
              <meta name="viewport" content="width=device-width, initial-scale=1"/>
              <title>Anki [${lib.toUpper zone}] — ${name}</title>
            </head>
            <body>
              <h1>Serveur de synchronisation Anki pour ${name}</h1>
              <p>Dans Anki, réglez le serveur de synchronisation auto-hébergé sur&nbsp;:</p>
              <pre>${syncUrl}</pre>
              <p>L'URL <strong>doit</strong> se terminer par une barre oblique «&nbsp;/&nbsp;».</p>
            </body>
          </html>
        '';
      in
      [
        (lib.nameValuePair "= /${name}" { return = "301 /${name}/"; })
        # Landing page. `= /${name}/` internally rewrites to `/${name}/index.html`,
        # which the exact location below serves as a file. The exact match
        # outranks the `/${name}/` proxy prefix, so the landing does not fall
        # through to the Anki backend. Aliasing the file directly on `= /${name}/`
        # instead is wrong: because the URI ends in `/`, nginx's index module
        # appends `index.html` a second time (…/index.html/index.html) and 500s.
        (lib.nameValuePair "= /${name}/" {
          extraConfig = ''
            rewrite ^ /${name}/index.html last;
          '';
        })
        (lib.nameValuePair "= /${name}/index.html" {
          alias = landingPage + "/index.html";
        })
        (lib.nameValuePair "/${name}/" {
          proxyPass = "http://127.0.0.1:${toString ankiPort}";
          extraConfig = ''
            rewrite ^/${name}/(.*) /$1 break;

            # Anki full syncs upload the whole collection in one request; media
            # syncs upload in small batches. Keep this in sync with the PoP.
            client_max_body_size 128m;
            proxy_request_buffering off;
            proxy_read_timeout 600s;
            proxy_send_timeout 600s;
          '';
        })
      ];
      usersLocations = builtins.concatMap mkLocationsForUser cfg.createUserSystemInstances;

      rootLocation = lib.nameValuePair "/" {
        alias = (pkgs.writeTextDir "index.html" ''
          <!DOCTYPE html>
          <html lang="fr">
            <head>
              <meta charset="utf-8"/>
              <meta name="viewport" content="width=device-width, initial-scale=1"/>
              <title>Anki [${lib.toUpper zone}]</title>
            </head>
            <body>
              <h1>Serveur de synchronisation Anki ${lib.toUpper zone}</h1>
              <p>Veuillez ajouter votre nom d'utilisateur à l'URL, terminé par «&nbsp;/&nbsp;».</p>
            </body>
          </html>
        '') + "/";
        index = "index.html";
      };
    in
    {
      listen = [
        {
          addr = cfg.listenAddr;
          port = 80;
        }
      ];
      extraConfig = ''
        ${lib.concatMapStringsSep "\n" (addr: "allow ${addr.v4};") popAddresses}
        deny all;

        proxy_buffering off;
      '';
      locations = builtins.listToAttrs (usersLocations ++ [ rootLocation ]);
    };
  };
}
