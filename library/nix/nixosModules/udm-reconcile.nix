{
  config,
  lib,
  pkgs,
  self,
  utils,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  cfg = config.clan-destiny.udm-reconcile;
  vars = config.clan.core.vars.generators.clan-destiny-udm-reconcile;
  toolbelt = self.inputs.destiny-core.packages.${system}.toolbelt;
in
{
  options.clan-destiny.udm-reconcile = {
    enable = lib.mkEnableOption "reconcile kernel tunables on a Ubiquiti UDM over SSH";
    targetHost = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = "UDM management IP/host reachable from this machine.";
    };
    user = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "root";
      description = "SSH username configured in the UniFi console.";
    };
    onCalendar = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "hourly";
      description = "systemd OnCalendar for the reconcile timer.";
    };
  };

  config = lib.mkIf cfg.enable {
    clan.core.vars.generators.clan-destiny-udm-reconcile = {
      files.ssh-password = { };
      prompts.ssh-password = {
        description = "root SSH password for the gateway at ${cfg.targetHost} (UniFi console → System → SSH)";
        type = "hidden";
        persist = true;
      };
      runtimeInputs = pkgs: with pkgs; [ coreutils gawk ];
      script = ''
        trim() {
          awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print }'
        }

        trim < "$prompts/ssh-password" > "$out/ssh-password"
      '';
    };

    systemd.services.udm-reconcile = {
      description = "Reconcile kernel tunables on the gateway (${cfg.targetHost})";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        # escapeSystemdExecArgs doubles `%` to `%%` (nixos/lib/utils.nix), which
        # would defeat the `%d` credentials-directory specifier. Keep `%d/...`
        # out of the escaped args and append it as a literal token so systemd
        # expands it (the path has no characters that need escaping).
        ExecStart = "${utils.escapeSystemdExecArgs [
          (lib.getExe' toolbelt "clan-destiny")
          "udm" "reconcile"
          "--host" cfg.targetHost
          "--user" cfg.user
          "--password-file"
        ]} %d/udm-ssh-password";
        LoadCredential = [ "udm-ssh-password:${vars.files.ssh-password.path}" ];
        DynamicUser = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
        # DynamicUser + ProtectHome leave no writable home; give ssh one so it
        # does not warn about creating ~/.ssh. %T is the (private) tmp dir.
        Environment = "HOME=%T";
      };
    };

    systemd.timers.udm-reconcile = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
        RandomizedDelaySec = "300";
      };
    };
  };
}
