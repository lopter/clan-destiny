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
  quietFans = pkgs.writeShellApplication {
    name = "quiet-fans";
    runtimeInputs = [ pkgs.fd pkgs.coreutils ];
    text = ''
      PWM="''${1-100}"
      if [[ ! "$PWM" =~ ^[0-9]+$ ]] || (( PWM < 0 || PWM > 255 )) ; then
          printf "Invalid: must be a number between 0 and 255, got: %s\n" "$PWM"
          exit 1
      fi

      # See https://www.kernel.org/doc/html/latest/hwmon/nct6775.html
      PWM_ENABLE_MANUAL_MODE=1
      DEVICE="$(fd -p '^.+nct6775.+hwmon[0-9]+$' /sys/devices)"

      cd "$DEVICE"

      for p in pwm?_enable ; do
        echo "$PWM_ENABLE_MANUAL_MODE" >"$p"
      done

      sleep 5

      for p in pwm? ; do
        echo "$PWM" >"$p"
      done
    '';
  };
in
{
  boot.initrd.availableKernelModules = [ "xhci_pci" "ahci" "nvme" "usb_storage" "uas" "usbhid" "sd_mod" "sr_mod" ];
  boot.initrd.kernelModules = [ "dm-snapshot" ];
  # Load modules in explicit order for stable hwmon numbering (@lassulus):
  boot.kernelModules = [ "kvm-amd" "nct6775" "k10temp" "amdgpu" ];

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  # btop's AMD GPU panel talks to the ROCm SMI library, which it dlopens at
  # runtime (librocm_smi64.so). The default btop ships no rpath to it, so the
  # load fails and the GPU never shows up. Build the rocmSupport variant on this
  # box (it patchelfs in rocm-smi); base-pkgs picks up this override transparently.
  nixpkgs.overlays = [
    (final: prev: {
      btop = prev.btop.override { rocmSupport = true; };
    })
  ];

  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  environment.systemPackages = [ quietFans ];

  hardware.fancontrol.enable = true;

  # 4 x Samsung M391A2K43DB1-CWE ECC UDIMMs, one per channel; amd64_edac
  # reports SECDED on all eight ranks.
  clan-destiny.services.rasdaemon.enable = true;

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
  hardware.display.outputs."DP-1" = {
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

  # Pin games to NUMA node 1 since it's the one closest the first PCIe slot:
  clan-destiny.gaming.numaIsolation = {
    enable = true;
    gameCPUs = "8-15,24-31"; # lscpu: NUMA node1 CPU(s)
    housekeepingCPUs = "0-7,16-23"; # NUMA node0
    memoryNode = "1";
  };

  # Workaround resume-from-suspend issues with the builtin NICs
  services.udev.extraRules = ''
    SUBSYSTEM=="pci", ATTR{vendor}=="0x8086", ATTR{device}=="0x1539", ATTR{power/control}="on"
  '';
}
