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
# house pattern): the host running the VM sets `clan-destiny.etke-cc.enable =
# true`. The `diskImage` and `qmpSocket` paths are declared OUTSIDE the
# enable gate, with defaults, so they resolve on every host -- the backups
# module's etke-cc job (whose pre/post-dump hooks embed these paths) is
# fleet-wide in jobsByName and is serialized into the JSON of every host that
# participates in it, including the rsync server (ashpool), not just the VM
# host. Sourcing them from an enable-only binding would break ashpool's eval
# with "option used but not defined".
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan-destiny.etke-cc;
  inherit (config.clan-destiny.typed-tags) interfacesByRole;

  vmName = "etke-cc";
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
  diskDir = builtins.dirOf diskImage;
  qmpSocket = cfg.qmpSocket;
  runtimeDir = builtins.dirOf qmpSocket;
  runtimeDirName = builtins.baseNameOf runtimeDir;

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
in
{
  options.clan-destiny.etke-cc = {
    enable = lib.mkEnableOption "the ${vmName} QEMU VM";
    diskImage = lib.mkOption {
      type = lib.types.path;
      default = "/stash/volumes/qemu-${vmName}/disk.raw";
      description = ''
        Path to the ${vmName} VM's raw disk image. Declared fleet-wide (with a
        default) because the backups module's etke-cc job hooks embed it and
        that job is serialized into every participating host's config JSON.
      '';
    };
    qmpSocket = lib.mkOption {
      type = lib.types.path;
      default = "/run/qemu-${vmName}/qmp.sock";
      description = ''
        Path to the ${vmName} VM's QMP control socket. The VM listens on it and
        the backups snapshot hooks dial it; declared fleet-wide (with a
        default) for the same reason as `diskImage`. Its parent directory names
        the systemd RuntimeDirectory, so keep it under /run/<name>/.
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
          privateKey = { };
        };
        runtimeInputs = pkgs: [ pkgs.openssh ];
        script = ''
          ssh-keygen -t ed25519 -N "" -C "" -f "$out/key"
          mv "$out/key" "$out/privateKey"
          mv "$out/key.pub" "$out/publicKey"
        '';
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

      preStart = "${genSeedIso}/bin/gen-seed-iso-${vmName}";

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
        RuntimeDirectory = runtimeDirName;
        KillMode = "none";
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

        echo "Writing Ubuntu cloud image to ${diskImage}..."
        ${pkgs.qemu_kvm}/bin/qemu-img convert -O raw ${ubuntuImage} ${diskImage}
        ${pkgs.qemu_kvm}/bin/qemu-img resize -f raw ${diskImage} 200G

        echo "Done. The VM will start on next boot, or run:"
        echo "  systemctl start qemu-${vmName}"
      '')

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
