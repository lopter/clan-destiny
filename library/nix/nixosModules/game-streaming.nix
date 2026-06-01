{ config, lib, pkgs, ... }:
let
  inherit (config.lib.clan-destiny) ports;

  cfg = config.clan-destiny.gameStreaming;

  kscreen = "${pkgs.kdePackages.libkscreen}/bin/kscreen-doctor";

  lanInterfaces = config.clan-destiny.typed-tags.interfacesByRole.lan;

  portSet = ps: lib.concatMapStringsSep ", " toString (lib.attrValues ps);
in
{
  options.clan-destiny.gameStreaming = {
    enable = lib.mkEnableOption "the Sunshine game-streaming host for Moonlight";
    allowedClients = lib.mkOption {
      description = ''
        Source IPv4 addresses allowed to reach Sunshine, on the LAN interface(s)
        (`clan-destiny.typed-tags.interfacesByRole.lan`). Requires the nftables
        firewall. Add a Tailscale IP + the `tailscale0` interface (via the `lan`
        role or another role wired into this module) for streaming off-LAN.
      '';
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
    };
    outputName = lib.mkOption {
      description = ''
        Which display Sunshine's KMS capture grabs, pinning it to a single
        output on a multi-monitor host. This is the monitor *index* as a string
        (e.g. "1"), NOT the connector name ("DP-1"): Sunshine's Linux/KMS
        capture parses `output_name` as an integer index into its detected
        monitor list (`util::from_view` in `kmsgrab.cpp`), so "DP-1" parses as 0
        and silently captures the wrong output.

        Find the index in Sunshine's own log, which prints a "KMS monitor list"
        with one `Monitor <index> is <connector>: <description>` line per
        output:

            journalctl --user -u sunshine | grep -i monitor

        e.g. `Monitor 1 is DP-1: LNX QHD_60` means the DP-1 output is index "1".

        Leave null on single-monitor hosts; Sunshine then captures its default
        (index 0).
      '';
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      example = "1";
    };
  };

  config = lib.mkIf cfg.enable {
    services.sunshine = {
      enable = true;
      capSysAdmin = true; # required for `capture = kms` DRM/KMS screen capture
      openFirewall = false; # opened per-client on the LAN below
      autoStart = true; # user service in graphical-session.target
      settings = {
        sunshine_name = "wintermute";
        encoder = "vaapi"; # RX 9070 / RDNA4 (AMF alternative: "amdvce")
        adapter_name = "/dev/dri/renderD128";
        capture = "kms"; # fallback: "kwin" (KDE screencast portal)
        hevc_mode = 2; # advertise HEVC (client is HEVC-capable, not AV1)
        av1_mode = 0; # auto; the UHD 620 client can't decode AV1 anyway
        min_log_level = "info";
      }
      # Pin KMS capture to a single output by its monitor index. Without it a
      # multi-monitor host defaults to index 0 and streams the wrong display.
      // lib.optionalAttrs (cfg.outputName != null) {
        output_name = cfg.outputName;
      };
      # Flip the spare 1440p DP-1 output on while streaming the desktop, off after.
      applications.apps = [
        {
          name = "Desktop (1440p)";
          prep-cmd = [
            {
              do = "${kscreen} output.DP-1.enable";
              undo = "${kscreen} output.DP-1.disable";
            }
          ];
          auto-detach = "true";
        }
      ];
    };

    # extraInputRules is nftables-only; enable it explicitly (also done by
    # syncthing/monfree repo-wide -- idempotent).
    networking.nftables.enable = true;

    # Open Sunshine's ports only to the configured client IPs, on the LAN
    # interface(s) -- nftables source-IP filter.
    networking.firewall.extraInputRules = lib.concatStringsSep "\n" (
      lib.concatMap (
        iface:
        map (ip: ''
          iifname "${iface}" ip saddr ${ip} tcp dport { ${portSet ports.sunshine.tcp} } accept comment "sunshine tcp <- ${ip}"
          iifname "${iface}" ip saddr ${ip} udp dport { ${portSet ports.sunshine.udp} } accept comment "sunshine udp <- ${ip}"
        '') cfg.allowedClients
      ) lanInterfaces
    );
  };
}
