# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Provision a NixOS VM via QEMU to host a machine from a *separate* test clan.
#
# Unlike the etke-cc VM (Ubuntu + cloud-init), this VM runs NixOS and is meant
# to be installed and managed by a different clan over SSH. The bootstrap flow:
#
# - The VM boots our own NixOS installer ISO (the same one built by
#   `nixosConfigurations.nixos-installer-x86_64-linux`, see flake.nix). That
#   image already ships root's SSH key and sshd, so the live system is reachable
#   over the LAN without any cloud-init-style seeding.
# - From the test clan, run e.g.
#       clan machines install <machine> --target-host root@<vm-ip>
#   to partition the VM's blank disk and install NixOS onto it.
# - Once installed, the VM boots NixOS from its own disk (UEFI/systemd-boot via
#   OVMF); the installer ISO is only used again if the disk is empty.
#
# The VM gets:
# - 4 GiB of memory;
# - 4 vCPUs;
# - A macvtap interface on a VLAN over the LAN for bridged networking;
# - A 40 GiB raw disk image on the NVMe SSD (Btrfs, nodatacow);
# - UEFI firmware (OVMF) with a persistent NVRAM vars file so the boot entry the
#   test clan registers during install survives host reboots.
#
# Run `init-clan-test` on the host to create the disk image before first boot.
{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.clan-test;
  inherit (config.clan-destiny.typed-tags) interfacesByRole;

  vmName = "clan-test";
  vlanClanTest = cfg.vlanId;

  lanInterface = builtins.head interfacesByRole.lan;
  vlanInterfaceName = "${lanInterface}.${toString vlanClanTest}";
  # Linux caps interface names at 15 chars (IFNAMSIZ - 1), so we cannot use the
  # `macvtap-` prefix here: `macvtap-clan-test` is 17 chars and systemd-networkd
  # silently drops the netdev. `mvtap-` keeps us within the limit (asserted
  # below).
  macvtapName = "mvtap-${vmName}";

  diskDir = "/stash/volumes/qemu-${vmName}";
  diskImage = "${diskDir}/disk.raw";
  diskSize = "40G";
  ovmfVars = "${diskDir}/OVMF_VARS.fd";

  installerIso = "dummy"; # for reinstall replace "dummy" with self.nixosConfigurations.nixos-installer-clan-test-x86_64-linux.config.system.build.isoImage
in
{
  options.clan-destiny.clan-test = {
    enable = lib.mkEnableOption "Turn the VM on or off";
    vlanId = lib.mkOption {
      type = lib.types.ints.between 1 4094;
      description = "VLAN ID for the ${vmName} VM's macvtap interface.";
    };
    macAddress = lib.mkOption {
      type = lib.types.strMatching "^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$";
      description = ''
        Locally administered unicast MAC address for the ${vmName} VM's
        macvtap interface. Generate one with:

            python3 -c "import secrets; b = secrets.token_bytes(6); print(f'{(b[0] & 0xFC) | 0x02:02x}:' + ':'.join(f'{x:02x}' for x in b[1:]))"
      '';
    };
  };

  config = {
    assertions = [
      {
        assertion = builtins.length interfacesByRole.lan > 0;
        message = ''
          At least one LAN interface must be configured in
          `clan-destiny.typed-tags.interfacesByRole.lan` for the ${vmName} VM.
        '';
      }
      {
        # Over-long names are dropped by systemd-networkd at parse time, so the
        # macvtap is never created and the VM fails to start; catch it here.
        assertion = builtins.stringLength macvtapName <= 15;
        message = ''
          The macvtap interface name "${macvtapName}" is ${toString (builtins.stringLength macvtapName)} characters,
          but Linux limits interface names to 15. Shorten the macvtap name for
          the ${vmName} VM.
        '';
      }
      {
        assertion = builtins.stringLength vlanInterfaceName <= 15;
        message = ''
          The VLAN interface name "${vlanInterfaceName}" is ${toString (builtins.stringLength vlanInterfaceName)} characters,
          but Linux limits interface names to 15, for the ${vmName} VM.
        '';
      }
    ];

    systemd.network = {
      netdevs."20-vlan-${vmName}" = {
        netdevConfig = {
          Name = vlanInterfaceName;
          Kind = "vlan";
        };
        vlanConfig.Id = vlanClanTest;
      };

      netdevs."30-${macvtapName}" = {
        netdevConfig = {
          Name = macvtapName;
          Kind = "macvtap";
          MACAddress = cfg.macAddress;
        };
        extraConfig = ''
          [MACVTAP]
          Mode=bridge
        '';
      };

      # Shared with the etke-cc VM: this `30-<lan>` network is also declared by
      # etke-cc.nix. systemd-networkd applies a single .network per interface,
      # so both VMs hang their VLAN off the same physical-interface network; the
      # `vlan` lists merge by module concatenation (the rest of the config is
      # identical between the two definitions).
      networks."30-${lanInterface}" = {
        matchConfig.Name = lanInterface;
        vlan = [ vlanInterfaceName ];
        networkConfig = {
          DHCP = "yes";
          IPv6PrivacyExtensions = "kernel";
          MulticastDNS = true;
        };
      };

      networks."30-vlan-${vmName}" = {
        matchConfig.Name = vlanInterfaceName;
        macvtap = [ macvtapName ];
        linkConfig.RequiredForOnline = "no";
      };

      networks."40-${macvtapName}" = {
        matchConfig.Name = macvtapName;
        linkConfig = {
          ActivationPolicy = "up";
          RequiredForOnline = "no";
        };
        # The host side of the macvtap is a passive conduit for the VM and even
        # shares the VM's MAC, so the host must not claim any addresses on it.
        # Otherwise the host accepts the VLAN's router advertisements, SLAACs a
        # global IPv6 onto the conduit, and then contends with the VM for
        # inbound frames to that shared MAC — leaving the VM listening but
        # unreachable. (etke-cc avoids this only because its VLAN's RA happens
        # not to trigger host SLAAC.)
        networkConfig = {
          DHCP = "no";
          IPv6AcceptRA = false;
        };
      };
    };

    systemd.services."qemu-${vmName}" = lib.mkIf cfg.enable {
      description = "QEMU NixOS VM: ${vmName}";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      path = with pkgs; [
        coreutils
        qemu_kvm
        socat
      ];

      # OVMF needs a writable, *persistent* NVRAM file so the boot entry the
      # test clan registers during install survives host reboots. Seed it from
      # the read-only store template the first time only.
      preStart = ''
        if [ ! -e ${ovmfVars} ]; then
          install -m 0600 ${pkgs.OVMF.variables} ${ovmfVars}
        fi
      '';

      preStop = ''
        socat -t 5 - UNIX-CONNECT:"$RUNTIME_DIRECTORY/qmp.sock" <<CMDS
        {"execute": "qmp_capabilities"}
        {"execute": "system_powerdown"}
        CMDS
      '';

      script = ''
        MACVTAP_IFINDEX=$(cat /sys/class/net/${macvtapName}/ifindex)
        TAPDEV=/dev/tap''${MACVTAP_IFINDEX}

        while [ ! -e "$TAPDEV" ]; do sleep 0.1; done

        exec 3<>"$TAPDEV"

        MACADDR=$(cat /sys/class/net/${macvtapName}/address)
        # Uncomment for reinstall:
        # ISO=$(echo ${installerIso}/iso/*.iso)

        # Prefer the disk via an explicit bootindex (0 = disk, 1 = installer
        # CD): a blank disk falls through to the installer, an installed disk
        # boots straight up. `bootindex` is re-applied by the firmware on every
        # boot, unlike `-boot order=`, which OVMF's *persistent* NVRAM would
        # override (that is what made an installed VM keep booting the ISO).
        exec qemu-system-x86_64 \
          -name ${vmName} \
          -machine q35,accel=kvm \
          -cpu host \
          -smp 4 \
          -m 4096 \
          -display none \
          -drive if=pflash,format=raw,unit=0,readonly=on,file=${pkgs.OVMF.firmware} \
          -drive if=pflash,format=raw,unit=1,file=${ovmfVars} \
          -drive file=${diskImage},format=raw,if=none,id=disk,cache=none,aio=native \
          -device virtio-blk-pci,drive=disk,bootindex=0 \
          -boot menu=on \
          -netdev tap,id=net0,fd=3 \
          -device virtio-net-pci,netdev=net0,mac="$MACADDR" \
          -qmp unix:"$RUNTIME_DIRECTORY/qmp.sock",server,nowait \
          -chardev socket,id=serial0,path="$RUNTIME_DIRECTORY/console.sock",server=on,wait=off \
          -serial chardev:serial0

        # For reinstall:
        # -drive file="$ISO",format=raw,if=none,id=installer,readonly=on \
        # -device ide-cd,drive=installer,bootindex=1 \
      '';

      unitConfig.ConditionPathExists = diskImage;

      serviceConfig = {
        Type = "exec";
        RuntimeDirectory = "qemu-${vmName}";
        # `mixed`, not `none`: preStop asks the guest to power off via QMP, then
        # systemd SIGTERMs QEMU (which exits) if it hasn't. With `none` systemd
        # never kills QEMU, so a guest that ignores the ACPI powerdown (e.g. the
        # rescue installer ISO) survives `systemctl stop` and a subsequent
        # `start` stacks a second QEMU on the same macvtap — two VMs on one tap,
        # which breaks the guest's DHCP/connectivity.
        KillMode = "mixed";
        TimeoutStopSec = 120;
        Restart = "on-failure";
        RestartSec = 10;
      };
    };

    # Disable Btrfs CoW on the VM disk directory to prevent fragmentation:
    systemd.tmpfiles.rules = [
      "d ${diskDir} 0700 root root -"
      "h ${diskDir} - - - - +C"
    ];

    environment.systemPackages = [
      (pkgs.writeShellScriptBin "init-${vmName}" ''
        set -euo pipefail

        if [ -e ${diskImage} ]; then
          echo "${diskImage} already exists, aborting."
          echo "Remove it first if you want to re-initialize."
          exit 1
        fi

        # Ensure the directory exists with nodatacow before writing:
        systemd-tmpfiles --create

        echo "Creating ${diskSize} blank disk image at ${diskImage}..."
        ${pkgs.qemu_kvm}/bin/qemu-img create -f raw ${diskImage} ${diskSize}

        echo "Done. The VM will boot the installer ISO on next start, or run:"
        echo "  systemctl start qemu-${vmName}"
        echo
        echo "Then install a machine onto it from your test clan with:"
        echo "  clan machines install <machine> --target-host root@<vm-ip>"
      '')

      (pkgs.writeShellApplication {
        name = "console-${vmName}";
        runtimeInputs = [ pkgs.socat ];
        text = ''
          exec socat -,rawer,escape=0x1d \
            UNIX-CONNECT:/run/qemu-${vmName}/console.sock
        '';
      })
    ];
  };
}
