# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  andon = self.inputs.destiny-core.packages.${system}.andon;

  cfg = config.clan-destiny.andon;
  vars = config.clan.core.vars.generators.clan-destiny-andon;

  credentialName = "electricity-maps-api-token";

  # andon reads the token from its environment only. Load it from the
  # credential here so that it does not show up in the unit file or on the
  # command line.
  andonWithCredential = pkgs.writeShellScript "andon-with-credential" ''
    set -euo pipefail
    ANDON_ELECTRICITY_MAPS_API_TOKEN="$(< "$CREDENTIALS_DIRECTORY/${credentialName}")"
    export ANDON_ELECTRICITY_MAPS_API_TOKEN
    exec ${lib.getExe' andon "andon"}
  '';
in
{
  options.clan-destiny.andon = {
    enable = lib.mkEnableOption "andon, show the CAISO carbon intensity on a lightsd bulb";
    lightsdUrl = lib.mkOption {
      type = lib.types.nonEmptyStr;
      example = "unix:///run/lightsd/socket";
      description = "URL to the lightsd command socket.";
    };
    target = lib.mkOption {
      type = lib.types.nonEmptyStr;
      example = "#andon";
      description = ''
        The bulb to drive, in the lightsd target syntax: a label, #a-tag,
        or * for every bulb.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    clan.core.vars.generators.clan-destiny-andon = {
      files.${credentialName} = { };
      prompts.${credentialName} = {
        description = "Electricity Maps API token used by andon";
        type = "hidden";
        persist = true;
      };
      runtimeInputs = with pkgs; [
        coreutils
        gawk
      ];
      script = ''
        trim() {
          awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); printf "%s", $0 }'
        }

        trim < "$prompts/${credentialName}" > "$out/${credentialName}"
      '';
    };

    systemd.services.andon = {
      description = "Show the CAISO carbon intensity on the lightsd bulb ${cfg.target}";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment = {
        ANDON_LIGHTSD_URL = cfg.lightsdUrl;
        ANDON_LIGHTSD_TARGET = cfg.target;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = andonWithCredential;
        LoadCredential = [ "${credentialName}:${vars.files.${credentialName}.path}" ];
        DynamicUser = true;
        # If we run on the same host as lightsd, then get access to its Unix socket:
        SupplementaryGroups = lib.optional config.clan-destiny.lightsd.enable "lightsd";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
      };
    };

    systemd.timers.andon = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*:0/15";
        Persistent = true;
      };
    };
  };
}
