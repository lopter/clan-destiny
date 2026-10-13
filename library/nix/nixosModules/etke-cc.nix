# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Provision an Ubuntu LTS VM via QEMU for etke.cc (Matrix hosting).
#
# The VM gets:
# - 8 GiB of memory;
# - All host CPU cores;
# - A macvtap interface on a VLAN over the LAN for bridged networking;
# - A raw disk image on the NVMe SSD (Btrfs, nodatacow);
# - Cloud-init (NoCloud) for first-boot provisioning;
# - Only sshd listening on port 22.
#
# SSH host keys are generated via clan vars and injected through cloud-init
# so the VM identity is reproducible across re-provisions.
#
# Run `init-etke-cc` on the host to create the disk image before first boot.
#
# This is a fleet-wide, enable-gated module (the gitolite/vault-snapshooter
# house pattern): the clan-destiny/etke-cc clan service's host role enables it
# on the machine running the VM and builds the QMP snapshot hooks from
# `diskImage` and `qmpSocket`. The backup job's own row comes from
# `flake.lib.backups.jobsByName`, which reads
# `roles.host.settings.diskImage`; the host role assigns that setting to
# `diskImage` below, so the row and this module agree by construction.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan-destiny.etke-cc;
  inherit (config.clan-destiny.typed-tags) interfacesByRole;
  inherit (config.lib.clan-destiny) usergroups;

  vmName = "etke-cc";

  # The VM runs as this dedicated unprivileged user (uid/gid allocated in
  # destiny-config//library/nix/usergroups.nix) instead of root, so a guest or
  # QEMU escape lands here rather than as root on the host.
  qemuUser = "qemu-${vmName}";
  vlanEtkeCc = cfg.vlanId;

  vars = config.clan.core.vars.generators;
  sshdHostKeyVar = "clan-destiny-${vmName}-sshd-host-identity";
  lanInterface = builtins.head interfacesByRole.lan;
  vlanInterfaceName = "${lanInterface}.${toString vlanEtkeCc}";
  macvtapName = "macvtap-${vmName}";

  # The runtime directory the QMP/console/seed sockets live under. Derived
  # from `qmpSocket` so the VM and the backups hooks share one source of
  # truth for the socket path (the hooks dial cfg.qmpSocket directly).
  diskImage = cfg.diskImage;
  diskDir = dirOf diskImage;
  qmpSocket = cfg.qmpSocket;
  runtimeDir = dirOf qmpSocket;
  runtimeDirName = baseNameOf runtimeDir;

  ubuntuImage = pkgs.fetchurl {
    url = "https://cloud-images.ubuntu.com/releases/noble/release-20260225/ubuntu-24.04-server-cloudimg-amd64.img";
    hash = "sha256:08cv2sznq6ifvalpsaqv45qph66ifcdd6f5i8ms5r9d3x3sxk9ks";
  };

  genSeedIso = pkgs.writers.writePython3Bin "gen-seed-iso-${vmName}" {
    flakeIgnore = [ "E501" ];
    makeWrapperArgs = [
      "--set"
      "VM_NAME"
      vmName
      "--set"
      "SSHD_PRIVATE_KEY_PATH"
      "${vars.${sshdHostKeyVar}.files.privateKey.path}"
      "--set"
      "SSHD_PUBLIC_KEY_PATH"
      "${vars.${sshdHostKeyVar}.files.publicKey.path}"
      "--set"
      "ROOT_AUTHORIZED_KEYS_FILE"
      "${pkgs.writeText "${vmName}-root-authorized-keys" cfg.rootAuthorizedKeys}"
      "--prefix"
      "PATH"
      ":"
      "${lib.makeBinPath [ pkgs.cdrkit ]}"
    ];
  } (builtins.readFile ./etke-cc/gen-seed-iso.py);

  # Runs as root via a systemd '+' ExecStartPre, so it can grant the
  # unprivileged VM user the two host resources it cannot obtain itself:
  # - the macvtap character device, whose minor is the runtime ifindex of the
  #   macvtap link (created root:root 0600) and so cannot be a static
  #   DeviceAllow entry;
  # - the base disk image, which a root-run restore (or init-${vmName}) leaves
  #   owned by root; re-chowning it on every start makes it usable by QEMU
  #   without an extra operator step.
  preStartRoot = pkgs.writeShellApplication {
    name = "qemu-${vmName}-prestart-root";
    runtimeInputs = [ pkgs.coreutils ];
    text = # bash
      ''
        ifindex=$(cat /sys/class/net/${macvtapName}/ifindex)
        tapdev=/dev/tap''${ifindex}
        for _ in $(seq 1 100); do [ -e "$tapdev" ] && break; sleep 0.1; done
        if [ ! -e "$tapdev" ]; then
          echo "qemu-${vmName}: $tapdev never appeared for ${macvtapName}" >&2
          exit 1
        fi
        chown ${qemuUser}:${qemuUser} "$tapdev"
        if [ -e ${lib.escapeShellArg diskImage} ]; then
          chown ${qemuUser}:${qemuUser} ${lib.escapeShellArg diskImage}
        fi
      '';
  };
in
{
  options.clan-destiny.etke-cc = {
    enable = lib.mkEnableOption "the ${vmName} QEMU VM";
    diskImage = lib.mkOption {
      type = lib.types.path;
      default = "/stash/volumes/qemu-${vmName}/disk.raw";
      description = ''
        Path to the ${vmName} VM's raw disk image. The clan-destiny/etke-cc
        service's host role assigns it from
        `roles.host.settings.diskImage`, which is also what
        `flake.lib.backups.jobsByName` reads to build the backup job's
        `localPath`, so set the inventory setting rather than this option to
        move the image. Declared outside the enable gate (with a default) so it
        resolves on a host that does not run the VM.
      '';
    };
    qmpSocket = lib.mkOption {
      type = lib.types.path;
      default = "/run/qemu-${vmName}/qmp.sock";
      description = ''
        Path to the ${vmName} VM's QMP control socket. The VM listens on it
        and the backup snapshot hooks built by the clan-destiny/etke-cc
        service's host role dial it. Its parent directory names the systemd
        RuntimeDirectory, so keep it under /run/<name>/.
      '';
    };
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
    rootAuthorizedKeys = lib.mkOption {
      type = lib.types.lines;
      description = "SSH public keys authorized to log in as root on the ${vmName} VM.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.length interfacesByRole.lan > 0;
        message = ''
          At least one LAN interface must be configured in
          `clan-destiny.typed-tags.interfacesByRole.lan` for the ${vmName} VM.
        '';
      }
    ];

    clan.core.vars.generators = {
      ${sshdHostKeyVar} = {
        files = {
          publicKey.secret = false;
          privateKey = {
            owner = qemuUser;
            group = qemuUser;
          };
        };
        runtimeInputs = [ pkgs.openssh ];
        script = ''
          ssh-keygen -t ed25519 -N "" -C "" -f "$out/key"
          mv "$out/key" "$out/privateKey"
          mv "$out/key.pub" "$out/publicKey"
        '';
      };

    };

    users = with usergroups.users.${qemuUser}; {
      groups.${qemuUser} = { inherit gid; };
      users.${qemuUser} = {
        inherit uid;
        group = qemuUser;
        isSystemUser = true;
        createHome = false;
      };
    };

    systemd.network = {
      netdevs."20-vlan-${vmName}" = {
        netdevConfig = {
          Name = vlanInterfaceName;
          Kind = "vlan";
        };
        vlanConfig.Id = vlanEtkeCc;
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

      # Higher priority than the default 99-ethernet-default-dhcp so we can
      # attach the VLAN to this specific LAN interface:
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
      };
    };

    systemd.services."qemu-${vmName}" = {
      description = "QEMU Ubuntu VM: ${vmName}";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      path = with pkgs; [
        coreutils
        qemu_kvm
        socat
      ];

      preStop = ''
        socat -t 5 - UNIX-CONNECT:${lib.escapeShellArg qmpSocket} <<CMDS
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
        NPROC=$(nproc)

        exec qemu-system-x86_64 \
          -name ${vmName} \
          -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
          -machine q35,accel=kvm \
          -cpu host \
          -smp "$NPROC" \
          -m 8192 \
          -nographic \
          -serial mon:stdio \
          -drive file=${diskImage},format=raw,if=virtio,cache=none,aio=native \
          -drive file="$RUNTIME_DIRECTORY/seed.iso",format=raw,if=virtio,media=cdrom,readonly=on \
          -netdev tap,id=net0,fd=3 \
          -device virtio-net-pci,netdev=net0,mac="$MACADDR" \
          -qmp unix:${lib.escapeShellArg qmpSocket},server,nowait \
          -chardev socket,id=serial1,path="$RUNTIME_DIRECTORY/console.sock",server=on,wait=off \
          -serial chardev:serial1
      '';

      unitConfig.ConditionPathExists = diskImage;

      serviceConfig = {
        Type = "exec";
        User = qemuUser;
        Group = qemuUser;
        SupplementaryGroups = [ "kvm" ];

        # Ordered ExecStartPre: root sets up the tap node and disk ownership
        # ('+' runs it as root, exempt from User=/the sandbox), then the seed
        # ISO is generated as the VM user (it reads the VM-owned private key).
        ExecStartPre = [
          "+${preStartRoot}/bin/qemu-${vmName}-prestart-root"
          "${genSeedIso}/bin/gen-seed-iso-${vmName}"
        ];

        # The QMP socket is a guest-privileged control channel; keep the runtime
        # dir private so no other unprivileged local user can reach it.
        RuntimeDirectory = runtimeDirName;
        RuntimeDirectoryMode = "0700";

        KillMode = "none";
        TimeoutStopSec = 120;
        Restart = "on-failure";
        RestartSec = 10;

        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        RestrictSUIDSGID = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ diskDir ];
        ProtectHome = true;
        PrivateTmp = true;
        UMask = "0077";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        LockPersonality = true;
        RestrictRealtime = true;
        RestrictNamespaces = true;
        ProtectProc = "invisible";
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
        SystemCallErrorNumber = "EPERM";
        RestrictAddressFamilies = [ "AF_UNIX" ];
        IPAddressDeny = "any";
        RemoveIPC = true;
      };
    };

    # Disable Btrfs CoW on the VM disk directory to prevent fragmentation:
    systemd.tmpfiles.rules = [
      "d ${diskDir} 0700 ${qemuUser} ${qemuUser} -"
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

        echo "Writing Ubuntu cloud image to ${diskImage}..."
        ${pkgs.qemu_kvm}/bin/qemu-img convert -O raw ${ubuntuImage} ${diskImage}
        ${pkgs.qemu_kvm}/bin/qemu-img resize -f raw ${diskImage} 200G
        chown ${qemuUser}:${qemuUser} ${diskImage}

        echo "Done. The VM will start on next boot, or run:"
        echo "  systemctl start qemu-${vmName}"
      '')

      # Run as root (e.g. `sudo console-${vmName}`): the runtime directory
      # holding console.sock is now 0700 and owned by the VM user.
      (pkgs.writeShellApplication {
        name = "console-${vmName}";
        runtimeInputs = [ pkgs.socat ];
        text = ''
          exec socat -,rawer,escape=0x1d \
            UNIX-CONNECT:${lib.escapeShellArg (runtimeDir + "/console.sock")}
        '';
      })
    ];
  };
}
