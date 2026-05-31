{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.gameStreaming;

  kscreen = "${pkgs.kdePackages.libkscreen}/bin/kscreen-doctor";

  # Sunshine's ports, named in destiny-config (library/nix/ports.nix), re-exported
  # via `config.lib.clan-destiny.ports`.
  sunshinePorts = config.lib.clan-destiny.ports.sunshine;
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
      example = [ "192.168.0.10" ];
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
        # output_name = "<id of the DP-1 1440p output from the Sunshine log>";
        #   journalctl --user -u sunshine | grep -i 'Detected display'
        hevc_mode = 2; # advertise HEVC (client is HEVC-capable, not AV1)
        av1_mode = 0; # auto; the UHD 620 client can't decode AV1 anyway
        min_log_level = "info";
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
          iifname "${iface}" ip saddr ${ip} tcp dport { ${portSet sunshinePorts.tcp} } accept comment "sunshine tcp <- ${ip}"
          iifname "${iface}" ip saddr ${ip} udp dport { ${portSet sunshinePorts.udp} } accept comment "sunshine udp <- ${ip}"
        '') cfg.allowedClients
      ) lanInterfaces
    );
  };
}
