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

  # Rendered to the Nix store (world-readable): these are topology, not the
  # SSH secret, which stays in LoadCredential below.
  routingPolicyFile =
    (pkgs.formats.json { }).generate
      "udm-routing-policy.json"
      cfg.routingPolicyRules;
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
    routingPolicyRules = lib.mkOption {
      default = [ ];
      description = ''
        Extra `ip rule` routing-policy entries reconciled onto the UDM on
        every run. UniFi owns the base ruleset; these are (re-)installed on
        top and survive a UDM reboot or controller re-provision only until
        the next reconcile. Prefs must stay clear of the ones UniFi assigns.
      '';
      type = lib.types.listOf (lib.types.submodule {
        options = {
          family = lib.mkOption {
            type = lib.types.enum [ "inet" "inet6" ];
            default = "inet6";
            description = "Address family the rule matches.";
          };
          priority = lib.mkOption {
            type = lib.types.ints.between 1 32766;
            description = "Rule preference; also the reconcile key.";
          };
          action = lib.mkOption {
            type = lib.types.enum [
              "lookup"
              "unreachable"
              "blackhole"
              "prohibit"
            ];
            default = "lookup";
            description = "What the rule does when it matches.";
          };
          iif = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Match packets arriving on this interface.";
          };
          from = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Match packets with this source prefix.";
          };
          table = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Routing table to consult (action = lookup).";
          };
        };
      });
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
      runtimeInputs = with pkgs; [ coreutils gawk ];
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
          "--routing-policy-file" routingPolicyFile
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
