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

  alwaysOnDevices = [
    {
      name = "ErgoDox EZ (ZSA)";
      attrs = { idVendor = "3297"; };
    }
    {
      name = "YubiKey (Yubico)";
      attrs = { idVendor = "1050"; };
    }
    {
      name = "Logitech G500";
      attrs = { idVendor = "046d"; idProduct = "c068"; };
    }
    {
      name = "Music Streamer II (HRT)";
      attrs = { idVendor = "4852"; };
    }
  ];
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

  # Pin games to NUMA node 1 since it's the one closest the first PCIe slot:
  clan-destiny.gaming.numaIsolation = {
    enable = true;
    gameCPUs = "8-15,24-31"; # lscpu: NUMA node1 CPU(s)
    housekeepingCPUs = "0-7,16-23"; # NUMA node0
    memoryNode = "1";
  };

  services.udev.extraRules =
    lib.concatMapStrings (dev: ''
      # ${dev.name}
      ACTION=="add|bind", SUBSYSTEM=="usb", ${
        lib.concatStringsSep ", " (lib.mapAttrsToList (attr: value: ''ATTR{${attr}}=="${value}"'') dev.attrs)
      }, TEST=="power/control", ATTR{power/control}="on"
    '') alwaysOnDevices;

  powerManagement.powertop.postStart = lib.concatMapStrings (dev: ''
    ${lib.getExe' config.systemd.package "udevadm"} trigger --action=bind --subsystem-match=usb ${
      lib.concatStringsSep " " (lib.mapAttrsToList (attr: value: "--attr-match=${attr}=${value}") dev.attrs)
    }
  '') alwaysOnDevices;
}
