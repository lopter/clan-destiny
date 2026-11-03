# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, ... }:
let
  inherit (config.lib.clan-destiny) ports;

  cfg = config.clan-destiny.gameStreaming;

  kscreen = "${pkgs.kdePackages.libkscreen}/bin/kscreen-doctor";

  # The connector `outputName` below refers to, and that the "Desktop (1600p)"
  # app toggles. Aliased so the three uses cannot drift apart.
  captureConnector = "DP-1";

  # Sunshine resolves `output_name` exactly once, in the encoder probe it runs at
  # service startup, so the captured head has to be live *before* sunshine.service
  # starts; an app-level prep-cmd runs far too late to help. kscreen-doctor exits 0
  # even when KWin refuses the change, so confirm the connector's DRM state rather
  # than trust its status.
  enableCaptureHead = pkgs.writeShellApplication {
    name = "sunshine-enable-capture-head";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      shopt -s nullglob

      ${kscreen} "output.${captureConnector}.enable" || true

      for state in /sys/class/drm/card*-${captureConnector}/enabled ; do
          if [ "$(cat "$state")" = "enabled" ] ; then
              exit 0
          fi
      done

      printf 'Could not enable %s, the output Sunshine captures.\n' "${captureConnector}"
      printf 'Sunshine would start with no encoder at all ("Fatal: Unable to find\n'
      printf 'display or encoder during startup") and refuse every stream, so fail now.\n'
      printf 'Run "kscreen-doctor -o" to see whether the connector is present and\n'
      printf 'whether KWin kept it disabled, and "journalctl -k | grep -i drm" to see\n'
      printf 'whether the driver rejected the modeset.\n'
      exit 1
    '';
  };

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

        e.g. `Monitor 1 is DP-1: LNX WQXGA_60` means the DP-1 output is index "1".

        Leave null on single-monitor hosts; Sunshine then captures its default
        (index 0).
      '';
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      example = "1";
    };
  };

  config = lib.mkIf cfg.enable {
    # Force a 1600p60 mode on the spare, unplugged DP-1 connector so KWin exposes a
    # second headless screen for Sunshine to capture, while HDMI-A-1 (the PiKVM,
    # capped at 1920x1200) keeps console/BIOS access. The timing is `cvt 2560 1600
    # 60 -r` (CVT-RB, 59.97 Hz), which shares the horizontal half of the 1440p line
    # it replaces and only raises the vertical totals and the pixel clock. cvt emits
    # `+hsync -vsync`; the inverted polarity kept here follows the nixpkgs example
    # (nixos/modules/services/hardware/display.nix:173) and is inert regardless,
    # since nothing is plugged in to receive the sync signals. The name must be
    # <= 12 chars or the module throws, and 2560x1600 is WQXGA, not QHD. This emits
    # `video=DP-1:e drm.edid_firmware=DP-1:edid/WQXGA_60.bin` as kernel params.
    hardware.display.edid.modelines."WQXGA_60" =
      "268.50 2560 2608 2640 2720 1600 1603 1609 1646 -hsync +vsync";
    hardware.display.outputs.${captureConnector} = {
      edid = "WQXGA_60.bin";
      mode = "e"; # force-enable the connector even when nothing is plugged in
    };

    # ...but forcing the connector on is not enough on its own: since kwin 6.7.4
    # `DrmGpu::assignOutputLayers` hands every spare overlay plane to a lone output
    # (kwin-6.7.5 src/backends/drm/drm_gpu.cpp:917-927), and amdgpu then rejects the
    # atomic commit that adds a second one. DP-1 could no longer be enabled beside
    # HDMI-A-1 ("applying config failed! The driver rejected the output
    # configuration"), which left Sunshine's KMS capture unable to resolve its
    # monitor index. Either connector works alone; only the two-output commit fails.
    #
    # Switching overlays off costs nothing here: for release builds
    # `DrmOutput::recommendsOverlayUse` (src/backends/drm/drm_output.cpp:354-366)
    # already returns false on amdgpu, so only i915/Xe ever delegate windows to
    # overlay planes -- the plane assignment was pure liability on this box. This
    # also silences the `Unsupported screen format RA24` spam, which came from
    # probing DRM_FORMAT_RGBA8888: amdgpu advertises it in `rgb_formats`
    # (linux-6.18 drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm_plane.c:52) but
    # has no case for it when converting to a DC format (amdgpu_dm.c:6047).
    #
    # `environment.sessionVariables` reaches kwin because /etc/pam.d/systemd-user
    # loads /etc/pam/environment via pam_env, so the systemd user manager exports it.
    environment.sessionVariables.KWIN_USE_OVERLAYS = "0";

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
        # Advertise HEVC Main. Both clients hardware-decode it and prefer it
        # over H.264 on their own; HDR is off, so Main10 (mode 3) is moot.
        hevc_mode = 2;
        # Auto. Neither client can decode AV1: lady-3jane's UHD 620 predates it,
        # and straylight's M2 only gained an AV1 block with the M3.
        av1_mode = 0;
        min_log_level = "info";
      }
      # Pin KMS capture to a single output by its monitor index. Without it a
      # multi-monitor host defaults to index 0 and streams the wrong display.
      // lib.optionalAttrs (cfg.outputName != null) {
        output_name = cfg.outputName;
      };
      # Flip the spare 1600p DP-1 output on while streaming the desktop, off after.
      # The `undo` is only safe because ExecStartPre below puts the output back
      # before any later start of sunshine.service: KWin persists whatever this
      # leaves behind into ~/.config/kwinoutputconfig.json, so on its own it turns
      # the capture head off permanently and the next startup finds no monitor.
      applications.apps = [
        {
          name = "Desktop (1600p)";
          prep-cmd = [
            {
              do = "${kscreen} output.${captureConnector}.enable";
              undo = "${kscreen} output.${captureConnector}.disable";
            }
          ];
          auto-detach = "true";
        }
      ];
    };

    # Bring the capture head up before Sunshine probes for an encoder. The unit
    # is already ordered After=graphical-session.target, so KWin is up and the
    # user manager has exported WAYLAND_DISPLAY by the time this runs; a failure
    # here is retried by the module's own Restart=on-failure/RestartSec=5s.
    systemd.user.services.sunshine.serviceConfig.ExecStartPre =
      lib.mkIf (cfg.outputName != null) "${enableCaptureHead}/bin/sunshine-enable-capture-head";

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
