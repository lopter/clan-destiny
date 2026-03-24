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
# SSH host keys and a root keypair are generated via clan vars and injected
# through cloud-init so the VM identity is reproducible across re-provisions.
#
# Run `init-etke-cc` on the host to create the disk image before first boot.
{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.etke-cc;
  inherit (config.clan-destiny.typed-tags) interfacesByRole knownSshKeys;

  vmName = "etke-cc";
  vlanEtkeCc = cfg.vlanId;

  vars = config.clan.core.vars.generators;
  sshdHostKeyVar = "clan-destiny-${vmName}-sshd-host-identity";
  rootSshKeyVar = "clan-destiny-${vmName}-root-ssh-identity";

  lanInterface = builtins.head interfacesByRole.lan;
  vlanInterfaceName = "${lanInterface}.${toString vlanEtkeCc}";
  macvtapName = "macvtap-${vmName}";

  diskDir = "/stash/volumes/qemu-${vmName}";
  diskImage = "${diskDir}/disk.raw";

  ubuntuImage = pkgs.fetchurl {
    url = "https://cloud-images.ubuntu.com/releases/noble/release-20260225/ubuntu-24.04-server-cloudimg-amd64.img";
    hash = "sha256:08cv2sznq6ifvalpsaqv45qph66ifcdd6f5i8ms5r9d3x3sxk9ks";
  };

  authorizedKeys =
    [ vars.${rootSshKeyVar}.files.publicKey.value ]
    ++ builtins.attrValues knownSshKeys;

  authorizedKeysYaml = lib.concatMapStringsSep "\n"
    (key: "      - ${key}")
    authorizedKeys;

  metaDataFile = pkgs.writeText "${vmName}-cloud-init-meta-data" (builtins.toJSON {
    instance-id = vmName;
    local-hostname = vmName;
  });

  networkConfigFile = pkgs.writeText "${vmName}-cloud-init-network-config" ''
    version: 2
    ethernets:
      id0:
        match:
          driver: virtio_net
        dhcp4: true
        dhcp6: true
  '';

  # user-data is split in two halves; the SSH host keys from clan vars are
  # inserted between them at service start time:
  userDataBefore = pkgs.writeText "${vmName}-cloud-init-user-data-before" ''
    #cloud-config
    hostname: ${vmName}
    manage_etc_hosts: true

    users:
      - name: root
        lock_passwd: true
        ssh_authorized_keys:
    ${authorizedKeysYaml}

    disable_root: false
    ssh_pwauth: false

    ssh_keys:
      ed25519_private: |
  '';

  userDataAfter = pkgs.writeText "${vmName}-cloud-init-user-data-after" ''

    runcmd:
      - systemctl disable --now snapd.service snapd.socket snapd.seeded.service || true
      - systemctl disable --now multipathd.service multipathd.socket || true
      - systemctl disable --now ModemManager.service || true
      - systemctl disable --now networkd-dispatcher.service || true
      - apt-get purge -y snapd modemmanager || true

    package_update: true
    package_upgrade: true
    packages:
      - qemu-guest-agent

    power_state:
      mode: reboot
      condition: true
  '';
in
{
  options.clan-destiny.etke-cc = {
    vlanId = lib.mkOption {
      type = lib.types.ints.between 1 4094;
      default = 3;
      description = "VLAN ID for the ${vmName} VM's macvtap interface.";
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
    ];

    # -- Vars generators ---------------------------------------------------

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

      ${rootSshKeyVar} = {
        files = {
          publicKey.secret = false;
          privateKey = { };
        };
        runtimeInputs = pkgs: [ pkgs.openssh ];
        script = ''
          ssh-keygen -t ed25519 -N "" -C "root@${vmName}" -f "$out/key"
          mv "$out/key" "$out/privateKey"
          mv "$out/key.pub" "$out/publicKey"
        '';
      };
    };

    # -- Networking (systemd-networkd) --------------------------------------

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

    # -- QEMU service -------------------------------------------------------

    systemd.services."qemu-${vmName}" = {
      description = "QEMU Ubuntu VM: ${vmName}";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      path = with pkgs; [
        coreutils
        gnused
        qemu_kvm
      ];

      preStart = ''
        WORK=$(mktemp -d)
        trap 'rm -rf "$WORK"' EXIT

        cp ${metaDataFile} "$WORK/meta-data"
        cp ${networkConfigFile} "$WORK/network-config"

        {
          cat ${userDataBefore}
          sed 's/^/    /' ${vars.${sshdHostKeyVar}.files.privateKey.path}
          printf '  ed25519_public: '
          cat ${vars.${sshdHostKeyVar}.files.publicKey.path}
          cat ${userDataAfter}
        } > "$WORK/user-data"

        (cd "$WORK" && ${lib.getExe' pkgs.cdrkit "genisoimage"} \
          -output "$RUNTIME_DIRECTORY/seed.iso" \
          -volid cidata \
          -joliet \
          -rock \
          .)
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
          -qmp unix:"$RUNTIME_DIRECTORY/qmp.sock",server,nowait
      '';

      unitConfig.ConditionPathExists = diskImage;

      serviceConfig = {
        Type = "simple";
        RuntimeDirectory = "qemu-${vmName}";
        Restart = "on-failure";
        RestartSec = 10;
      };
    };

    # Disable Btrfs CoW on the VM disk directory to prevent fragmentation:
    systemd.tmpfiles.rules = [
      "d ${diskDir} 0700 root root -"
      "h ${diskDir} - - - - +C"
    ];

    # -- Helper to write the Ubuntu cloud image to the disk -----------------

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
    ];
  };
}
