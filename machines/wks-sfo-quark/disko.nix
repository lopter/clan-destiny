{
  config,
  lib,
  self,
  ...
}:
let
  inherit (self.lib) diskById diskPart;
  inherit (config.networking) hostName;

  hostId = lib.lists.last (builtins.split "-" hostName);

  # TODO: replace with the real NVMe disk-by-id from `ls /dev/disk/by-id/nvme-*`
  nvmeSSD = diskById "nvme-TODO_REPLACE_WITH_REAL_DISK_ID";

  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Discard/TRIM_support_for_solid_state_drives_(SSD)
  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Disable_workqueue_for_increased_solid_state_drive_(SSD)_performance
  #
  # Turn those two to true on bare-metal, we're ok with the security
  # implications:
  allowDiscards = true;

  keyDrive = diskById "usb-General_UDisk_1508022049480487432812-0:0";
  zfsKeysDir = config.clan-destiny.load-zfs-keys.dir;

  ZfsBaseRootFsOptions = {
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
        device = nvmeSSD;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              priority = 1;
              start = "1M";
              size = "1G";
              type = "EF00";
              label = "quark-boot";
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
              label = "quark-swap";
              content = {
                type = "swap";
                discardPolicy = "both";
                randomEncryption = true;
              };
            };
            zfs = {
              priority = 3;
              size = "100%";
              label = "quark-zpool-system";
              content = {
                type = "zfs";
                pool = "quark-system";
              };
            };
          };
        };
      };
    }
    // zfsDevices;
    zpool = {
      quark-system = {
        type = "zpool";
        rootFsOptions = ZfsBaseRootFsOptions // {
          keylocation = "file://${zfsKeysDir}/zpool-quark-system.key";
        };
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
          home-kal = {
            type = "zfs_fs";
            options = {
              "com.sun:auto-snapshot" = "true";
              devices = "off";
              setuid = "off";
            };
          };
        };
      };
    };
  };

  clan-destiny.load-zfs-keys = {
    enable = true;
    device = diskPart 1 keyDrive;
    zpools = [ "${hostId}-system" ];
  };

  boot.zfs.devNodes = "/dev/disk/by-id";

  fileSystems = {
    "/" = {
      device = "quark-system/root";
      fsType = "zfs";
    };
    "/boot" = {
      device = diskPart 1 nvmeSSD;
      fsType = "vfat";
      options = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
    };
    "/var" = {
      device = "quark-system/var";
      fsType = "zfs";
    };
    "/nix" = {
      device = "quark-system/nix";
      fsType = "zfs";
    };
    "/tmp" = {
      device = "quark-system/tmp";
      fsType = "zfs";
    };
    "/stash/home/kal" = {
      device = "quark-system/home-kal";
      fsType = "zfs";
    };
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    (
      {
        device = diskPart 2 nvmeSSD;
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
