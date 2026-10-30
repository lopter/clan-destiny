# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  self,
  utils,
  ...
}:
let
  inherit (self.lib) mkLocalVirtualMac;
  inherit (self.inputs.destiny-config.lib) usergroups;

  cfg = config.clan-destiny.print-vm;
  hostConfig = config;

  vmName = cfg.name;

  macvtapName = "vm-${vmName}";
  # IFNAMSIZ in <linux/if.h> is 16, and it counts the terminating NUL.
  maxDeviceNameLength = 15;

  # Rename our only interface to something we
  # can easily use from the firewall ruleset:
  guestInterface = "lan0";

  microvmUser = "microvm";
  unitName = "microvm@${vmName}";
  macvtapUnitName = "microvm-macvtap-interfaces@${vmName}";

  # The device unit of the interface that the macvtap interface attaches to:
  parentDevice = "sys-subsystem-net-devices-${utils.escapeSystemdPath cfg.parentInterface}.device";

  usbIdType = lib.types.strMatching "[0-9a-f]{4}";

  usbDeviceModule = {
    options = {
      vendorId = lib.mkOption {
        type = usbIdType;
        description = ''
          The USB vendor ID of the device, as four lowercase hexadecimal
          digits, without `0x`: the part before the colon in `lsusb`.
        '';
        example = "04a9";
      };
      productId = lib.mkOption {
        type = usbIdType;
        description = ''
          The USB product ID of the device, as four lowercase hexadecimal
          digits, without `0x`: the part after the colon in `lsusb`.
        '';
        example = "1234";
      };
    };
  };

  routeModule = {
    options = {
      destination = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = "The network, in CIDR notation, that this route reaches.";
        example = "192.0.2.0/24";
      };
      gateway = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = ''
          The address of the gateway on the guest's segment that reaches
          `destination`.
        '';
        example = "198.51.100.1";
      };
    };
  };

  guestModule =
    { lib, ... }:
    {
      imports = [
        self.nixosModules.avahi
        self.nixosModules.print-server
        self.nixosModules.typed-tags
        self.inputs.destiny-config.nixosModules.typed-tags
        cfg.guest
      ];

      microvm = {
        hypervisor = "qemu";
        interfaces = [
          {
            type = "macvtap";
            id = macvtapName;
            mac = cfg.macAddress;
            macvtap = {
              link = cfg.parentInterface;
              mode = "bridge";
            };
          }
        ];

        # QEMU follows each device across unplugs and replugs on its own,
        # because it matches them by IDs rather than by bus address.
        devices = map (dev: {
          bus = "usb";
          path = "vendorid=0x${dev.vendorId},productid=0x${dev.productId}";
        }) cfg.usbDevices;

        # Without a share of /nix/store, microvm.nix puts the closure of the
        # guest in a read-only image instead (`storeOnDisk` defaults to true),
        # so no virtiofsd runs on the host for this guest. Without a volume, /
        # is a tmpfs.
        shares = [ ];
        volumes = [ ];
        storeDiskType = "erofs";

        # microvm.nix turns PCIe off on the `microvm` machine when USB devices
        # are the only devices passed through, but it adds `-device qemu-xhci`
        # anyway, which is a PCI device: QEMU 11.1 then refuses to start with
        # "No 'PCI' bus found for device 'qemu-xhci'". These are the options
        # that microvm.nix would use for that machine, with PCIe on.
        #
        # The sysbus xHCI controller (`usb`) stays on: microvm.nix puts
        # `-device usb-host` before `-device qemu-xhci`, and QEMU creates
        # devices in that order, so without a controller that the machine
        # brings up by itself, it fails with "No 'usb-bus' bus found". The
        # devices attach to the sysbus controller, and qemu-xhci stays empty.
        # The virtio devices stay virtio-mmio, which that machine still
        # accepts.
        qemu.machineOpts = {
          accel = "kvm"; # make sure we don't fallback on tcg (emulation)
          acpi = "on";
          mem-merge = "on";
          pcie = "on";
          pic = "off";
          pit = "off";
          rtc = "on";
          usb = "on";
        };
      };

      networking = {
        domain = lib.mkDefault hostConfig.networking.domain;
        useNetworkd = true;
        useDHCP = false;
        # The VLAN carries IPv4 only (see `address`), and there is nothing to
        # firewall on a family the guest does not have.
        enableIPv6 = false;
        nameservers = [ ];
      };

      systemd.network = {
        enable = true;
        links."10-${guestInterface}" = {
          matchConfig.MACAddress = cfg.macAddress;
          linkConfig.Name = guestInterface;
        };
        networks."20-${guestInterface}" = {
          matchConfig.Name = guestInterface;
          address = [ cfg.address ];
          # No default route: the guest answers the networks in `routes` and
          # can reach nothing else, whatever the rules on the gateway are.
          routes = map (route: {
            Destination = route.destination;
            Gateway = route.gateway;
          }) cfg.routes;
          networkConfig = {
            DHCP = "no";
            LinkLocalAddressing = "no";
            IPv6AcceptRA = false;
          };
        };
      };

      services.timesyncd.enable = false;

      clan-destiny.typed-tags.interfacesByRole.lan = [ guestInterface ];

      users.mutableUsers = false;
      users.users.root.hashedPassword = "!";
      users.allowNoPasswordLogin = true;

      documentation.enable = false;

      # The guest keeps no state, so it can follow the host.
      system.stateVersion = hostConfig.system.stateVersion;
    };
in
{
  imports = [ self.inputs.microvm.nixosModules.host ];

  options.clan-destiny.print-vm = {
    enable = lib.mkEnableOption "the print server, in a QEMU microVM of its own";

    name = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "print-${lib.head (lib.drop 1 (lib.splitString "-" config.networking.hostName))}";
      defaultText = lib.literalExpression ''"print-<site>"'';
      description = ''
        The name of the VM, which is also its host name. The default takes the
        site from the name of the host: `print-sfo` on `nsrv-sfo-jaguar`.
      '';
      example = "print-sfo";
    };

    parentInterface = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        The host interface that the guest's macvtap interface attaches to.

        Make it a VLAN sub-interface that carries no address of the host, the
        way the IoT VLAN is set up for lightsd: the guest then has no path to
        the host but through the gateway, and the gateway decides what the
        guest may reach. A macvtap child and its parent cannot exchange
        traffic, so the host reaches the guest through the gateway too.
      '';
      example = "enp1s0.5";
    };

    macAddress = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = mkLocalVirtualMac {
        hostname = "${vmName}.${config.networking.hostName}";
        ifname = cfg.parentInterface;
      };
      defaultText = lib.literalExpression ''
        mkLocalVirtualMac {
          hostname = "''${name}.''${config.networking.hostName}";
          ifname = parentInterface;
        }
      '';
      description = ''
        The MAC address of the guest. The default is locally administered, and
        stable across rebuilds.
      '';
    };

    address = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        The IPv4 address of the guest, in CIDR notation.

        The address is static: the guest runs no DHCP client, so that the
        gateway can deny it everything, DHCP included. Keep it out of the DHCP
        pool of the VLAN.
      '';
      example = "198.51.100.2/28";
    };

    routes = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule routeModule);
      description = ''
        The networks that clients print from, and the gateway that reaches
        them. The guest gets no default route, so these are the only networks
        it can answer.
      '';
      example = [
        {
          destination = "192.0.2.0/24";
          gateway = "198.51.100.1";
        }
      ];
    };

    usbDevices = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule usbDeviceModule);
      default = [ ];
      description = ''
        The USB devices to pass through to the guest, matched by vendor and
        product ID.

        A udev rule gives each of them to the `${microvmUser}` user that QEMU
        runs as, and to it only. QEMU then claims the device through usbfs,
        which needs no IOMMU, and leaves every other USB device to the host.
      '';
      example = [
        {
          vendorId = "04a9";
          productId = "1234";
        }
      ];
    };

    guest = lib.mkOption {
      type = lib.types.deferredModule;
      default = { };
      description = ''
        A NixOS module merged into the configuration of the guest. This is
        where the print server itself is configured:
        `clan-destiny.print-server` and `hardware.printers`, and also where
        `microvm.mem` or `microvm.vcpu` go, if the defaults of microvm.nix
        are not enough.

        The guest uses the package set of the host, so unfree drivers are
        allow-listed in `clan-destiny.nixpkgs.unfreePredicates` on the host.
      '';
      example = lib.literalExpression ''
        { pkgs, ... }: {
          clan-destiny.print-server = {
            enable = true;
            drivers = [ pkgs.cnijfilter2 ];
          };
        }
      '';
    };
  };

  config = lib.mkMerge [
    {
      # This module is imported on every host, and so is the host module of
      # microvm.nix, which is enabled unless told otherwise:
      microvm.host.enable = lib.mkDefault cfg.enable;
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = builtins.stringLength macvtapName <= maxDeviceNameLength;
          message =
            "clan-destiny.print-vm.name names the macvtap interface `${macvtapName}`, which is "
            + "${toString (builtins.stringLength macvtapName)} characters long and the kernel "
            + "allows ${toString maxDeviceNameLength}. Use a shorter name.";
        }
        {
          assertion = cfg.routes != [ ];
          message =
            "clan-destiny.print-vm.routes is empty: the guest has no default route, so it "
            + "could answer no client off its own segment. List the networks that clients "
            + "print from, and the gateway of the VLAN that reaches them.";
        }
      ];

      microvm.vms.${vmName} = {
        specialArgs = { inherit self; };
        config = guestModule;
      };

      users.users.${microvmUser}.uid = usergroups.users.${microvmUser}.uid;

      # QEMU claims the devices through usbfs, and a host driver bound to the
      # printer would hold its interface first:
      boot.blacklistedKernelModules = lib.mkIf (cfg.usbDevices != [ ]) [ "usblp" ];

      # usbfs nodes are 0664 root:root by default. Each device passed through
      # goes to the user QEMU runs as, and to it only. The device cgroup below
      # lets QEMU open any usbfs node, so this rule is what keeps QEMU from
      # writing to the other devices, the USB key of the LUKS volume among
      # them. On a file descriptor opened read-only, usbfs serves the
      # descriptors of the device and nothing else: usbdev_do_ioctl() and
      # usbdev_mmap() in drivers/usb/core/devio.c return EPERM without
      # FMODE_WRITE.
      services.udev.extraRules = lib.concatMapStrings (dev: ''
        SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="${dev.vendorId}", ATTR{idProduct}=="${dev.productId}", OWNER="${microvmUser}", MODE="0600"
      '') cfg.usbDevices;

      systemd.services.${macvtapUnitName} = {
        overrideStrategy = "asDropin";
        bindsTo = [ parentDevice ];
        after = [ parentDevice ];
      };

      # microvm.nix declares ${unitName} as a drop-in on its microvm@ template,
      # with little sandboxing. These settings merge into that drop-in. They
      # follow qemu-etke-cc in etke-cc.nix, minus what QEMU needs here: the
      # devices, and the netlink socket that libusb watches hotplug events on.
      systemd.services.${unitName}.serviceConfig = {
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        RestrictSUIDSGID = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ "${config.microvm.stateDir}/${vmName}" ];
        ProtectHome = true;
        PrivateTmp = true;
        UMask = "0077";

        # The tap device of the macvtap interface, KVM, and usbfs. The macvtap
        # device has a dynamic major number, which systemd resolves by the
        # name the driver registers in /proc/devices.
        DevicePolicy = "closed";
        DeviceAllow = [
          "/dev/kvm rw"
          "char-macvtap rw"
          "char-usb_device rw"
        ];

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

        # The QMP socket, and libusb's hotplug events. The guest's traffic
        # goes through the tap device, not through a socket of this unit.
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        IPAddressDeny = "any";
        RemoveIPC = true;
      };
    })
  ];
}
