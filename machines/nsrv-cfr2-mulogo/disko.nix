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
  inherit (self.lib) diskById diskPart;
  inherit (self.inputs.destiny-core.lib) idFromHostname;
  inherit (config.networking) hostName;

  hostId = idFromHostname hostName;
  mkZpool = self.lib.mkZpool config.networking.hostId;

  sataSSD = diskById "ata-SanDisk_X600_2.5_7MM_SATA_256GB_182292800740";

  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Discard/TRIM_support_for_solid_state_drives_(SSD)
  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Disable_workqueue_for_increased_solid_state_drive_(SSD)_performance
  #
  # Turn those two to true on bare-metal, we're ok with the security
  # implications:
  allowDiscards = true;

  ZfsBaseRootFsOptions = {
    acltype = "posix";
    aclmode = "passthrough";
    atime = "off";
    compression = "zstd";
    "com.sun:auto-snapshot" = "false";
    # Use legacy since we'll use the fileSystems option to mount the zfs
    # datasets (see note in `boot.zfs.extraPools`):
    mountpoint = "legacy";
    relatime = "on"; # effective when atime=on
    xattr = "sa";
    dnodesize = "auto";
  };

  mkZfsDisk =
    deviceId: deviceCfg:
    let
      inherit (deviceCfg) zpoolName;
      driveBayNo = lib.optionalString (deviceCfg ? driveBayNo) "-${deviceCfg.driveBayNo}";
    in
    {
      name = "zpool-${zpoolName}${driveBayNo}";
      value = {
        type = "disk";
        device = diskById deviceId;
        content = {
          type = "gpt";
          partitions = {
            zfs = {
              label = "zpool-${hostId}-${zpoolName}${driveBayNo}";
              start = "8M";
              content = {
                type = "zfs";
                pool = "${hostId}-${zpoolName}";
              };
            };
          };
        };
      };
    };

  zfsDevices = lib.mapAttrs' mkZfsDisk {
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
        device = sataSSD;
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
                pool = "${hostId}-system";
              };
            };
          };
        };
      };
    }
    // zfsDevices;
    zpool = {
      "${hostId}-system" = mkZpool {
        rootFsOptions = ZfsBaseRootFsOptions;
        options = {
          ashift = "12";
          autotrim = "on";
        };
        datasets = {
          root.type = "zfs_fs";
          nix = {
            type = "zfs_fs";
            options = {
              devices = "off";
              setuid = "off";
            };
          };
          var = {
            type = "zfs_fs";
            options = {
              devices = "off";
              setuid = "off";
            };
          };
          tmp = {
            type = "zfs_fs";
            options = {
              devices = "off";
              setuid = "off";
            };
          };
        };
      };
    };
  };

  boot.zfs.devNodes = "/dev/disk/by-id";

  clan-destiny = {
    load-zfs-keys.enable = false;
    services.smartd.enable = true;
  };

  fileSystems = {
    "/" = {
      device = "${hostId}-system/root";
      fsType = "zfs";
    };
    "/boot" = {
      device = diskPart 1 sataSSD;
      fsType = "vfat";
      options = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
    };
    "/var" = {
      device = "${hostId}-system/var";
      fsType = "zfs";
    };
    "/nix" = {
      device = "${hostId}-system/nix";
      fsType = "zfs";
    };
    "/tmp" = {
      device = "${hostId}-system/tmp";
      fsType = "zfs";
    };
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    (
      {
        device = diskPart 2 sataSSD;
        randomEncryption = {
          inherit allowDiscards;
          enable = true;
        };
      }
      // lib.optionalAttrs allowDiscards {
        discardPolicy = "both";
      }
    )
  ];
}
