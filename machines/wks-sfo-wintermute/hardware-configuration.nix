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

  # Force a 1440p60 mode on the spare, unplugged DP-1 connector so KWin exposes a
  # second headless screen for Sunshine to capture, while HDMI-A-1 (the PiKVM,
  # capped at 1920x1200) keeps console/BIOS access. The 2560x1440@60 modeline is
  # the documented PG278Q 1440p60 timing; the name must be <= 12 chars. This emits
  # `video=DP-1:e drm.edid_firmware=DP-1:edid/QHD_60.bin` as kernel params.
  hardware.display.edid.modelines."QHD_60" =
    "241.50 2560 2608 2640 2720 1440 1443 1448 1481 -hsync +vsync";
  hardware.display.outputs."DP-1" = {
    edid = "QHD_60.bin";
    mode = "e"; # force-enable the connector even when nothing is plugged in
  };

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
