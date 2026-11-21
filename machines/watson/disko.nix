# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  self,
  ...
}:
let
  inherit (self.lib) diskById diskPart mkZpool;
  inherit (self.inputs.destiny-core.lib) idFromHostname;
  inherit (config.networking) hostName;

  hostId = idFromHostname hostName;
  owner = self.lib.ci.ownership.ownerOf hostName;
  systemPool = "${hostId}-system";

  nvmeSSD = diskById "nvme-WDC_PC_SN720_SDAQNTW-512G-1001_1850B7800641";
  keyDrive = diskById "usb-USB_SanDisk_3.2Gen1_03022021042524070350-0:0";

  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Discard/TRIM_support_for_solid_state_drives_(SSD)
  #
  # On bare-metal we are ok with the security implications:
  allowDiscards = true;

  zfsKeysDir = config.clan-destiny.load-zfs-keys.dir;

  zfsBaseRootFsOptions = {
    acltype = "posix";
    aclmode = "passthrough";
    atime = "off";
    compression = "zstd";
    "com.sun:auto-snapshot" = "false";
    encryption = "on";
    keyformat = "passphrase";
    # Use legacy since we'll use the fileSystems option to mount the zfs
    # datasets (see note in `boot.zfs.extraPools`):
    mountpoint = "legacy";
    relatime = "on"; # effective when atime=on
    xattr = "sa";
    dnodesize = "auto";
  };

  noExecDatasetOptions = {
    devices = "off";
    setuid = "off";
  };
in
{
  # Note that using `enableConfig = false` and `legacy` ZFS mount points means
  # that `clan install` needs to be done in steps: the disko phase first, then
  # manually mount everything under `/mnt`, and finally the install phase.
  disko.enableConfig = false;
  disko.devices = {
    disk = {
      system = {
        type = "disk";
        device = nvmeSSD;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              priority = 1;
              start = "1M";
              size = "1G";
              type = "EF00";
              label = "${hostId}-boot";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
              };
            };
            swap = {
              priority = 2;
              size = "32G";
              label = "${hostId}-swap";
              content = {
                type = "swap";
                discardPolicy = "both";
                randomEncryption = true;
              };
            };
            zfs = {
              priority = 3;
              size = "100%";
              label = "${hostId}-zpool-system";
              content = {
                type = "zfs";
                pool = systemPool;
              };
            };
          };
        };
      };
    };
    zpool.${systemPool} = mkZpool config.networking.hostId {
      rootFsOptions = zfsBaseRootFsOptions // {
        keylocation = "file://${zfsKeysDir}/zpool-${systemPool}.key";
      };
      options = {
        ashift = "12";
        autotrim = "on";
      };
      datasets = {
        root.type = "zfs_fs";
        nix = {
          type = "zfs_fs";
          options = noExecDatasetOptions;
        };
        var = {
          type = "zfs_fs";
          options = noExecDatasetOptions;
        };
        tmp = {
          type = "zfs_fs";
          options = noExecDatasetOptions;
        };
      }
      // lib.optionalAttrs (owner != null) {
        "home-${owner}" = {
          type = "zfs_fs";
          options = noExecDatasetOptions // {
            "com.sun:auto-snapshot" = "true";
          };
        };
        # Its own dataset so that the zfs backup job, which sends one dataset
        # and not its children, leaves out what syncthing already replicates.
        "home-${owner}/syncthing" = {
          type = "zfs_fs";
          options = noExecDatasetOptions;
        };
      };
    };
  };

  clan-destiny = {
    load-zfs-keys = {
      enable = true;
      device = diskPart 1 keyDrive;
      zpools = [ systemPool ];
    };
    services.smartd.enable = true;
  };

  boot.initrd.supportedFilesystems.zfs = true;
  boot.supportedFilesystems.zfs = true;
  boot.zfs.devNodes = "/dev/disk/by-id";
  boot.zfs.forceImportRoot = false;

  fileSystems =
  let
    systemVolume = name: {
      device = "${systemPool}/${name}";
      fsType = "zfs";
    };
  in
  {
    "/" = systemVolume "root";
    "/boot" = {
      device = diskPart 1 nvmeSSD;
      fsType = "vfat";
      options = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
    };
    "/var" = systemVolume "var";
    "/nix" = systemVolume "nix";
    "/tmp" = systemVolume "tmp";
  }
  // lib.optionalAttrs (owner != null) {
    "/stash/home/${owner}" = systemVolume "home-${owner}";
    "/stash/home/${owner}/syncthing" = systemVolume "home-${owner}/syncthing";
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    ({
      device = diskPart 2 nvmeSSD;
      randomEncryption = {
        inherit allowDiscards;
        enable = true;
      };
    } // lib.optionalAttrs allowDiscards {
      discardPolicy = "both";
    })
  ];
}
