# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, self, ... }:
let
  inherit (self.lib) diskById diskPart;
  inherit (self.inputs.destiny-core.lib) idFromHostname;
  inherit (config.networking) hostName;

  hostId = idFromHostname hostName;
  mkZpool = self.lib.mkZpool config.networking.hostId;

  nvmeSSD = "/dev/disk/by-id/nvme-AirDisk_1TB_SSD_NF2015R000469P110N";

  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Discard/TRIM_support_for_solid_state_drives_(SSD)
  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Disable_workqueue_for_increased_solid_state_drive_(SSD)_performance
  #
  # Turn those two to true on bare-metal, we're ok with the security
  # implications:
  allowDiscards = true;
  bypassWorkqueues = true;

  keyDrive = "/dev/disk/by-id/usb-SanDisk_Cruzer_Fit_4C530001190616105345-0:0";

  # cryptsetup open --key-file /dev/disk/by-id/usb-SanDisk_Cruzer_Fit*\:0 --keyfile-size 4096 ${nvmeSSD} jellicent-luks
  luksSettings = { isSSD }: {
    keyFileSize = 4096;
    keyFileOffset = 64 * 1024;
    keyFile = keyDrive;
  } // lib.optionalAttrs isSSD {
    inherit allowDiscards bypassWorkqueues;
  };

  mkZfsDisk =
    driveBayNo: deviceId: # driveBayNo is labeled on each drive's tray
    {
      name = "zpool-storage-${driveBayNo}";
      value = {
        type = "disk";
        device = diskById deviceId;
        content = {
          type = "gpt";
          partitions = {
            zfs = {
              label = "${hostId}-zpool-storage-${driveBayNo}";
              start = "8M";
              content = {
                type = "zfs";
                pool = "${hostId}-storage";
              };
            };
          };
        };
      };
    };

  hddIdsByBay = {
    "1" = "ata-ST4000VN008-2DR166_ZDH3BBFN";
    "2" = "ata-ST8000VN004-3CP101_WWZBYN7Q";
  };
  zfsDevices = lib.mapAttrs' mkZfsDisk hddIdsByBay;

  zfsKeysDir = "/run/zfs-keys";

  familyUsers = builtins.attrNames self.inputs.destiny-config.lib.usergroups.familyUsers;
in
{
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
            luks = {
              priority = 3;
              size = "100%";
              label = "${hostId}-luks-system";
              content = {
                name = "${hostId}-system";
                type = "luks";
                settings = luksSettings { isSSD = true; };
                content = {
                  type = "btrfs";
                  extraArgs = [
                    "--metadata" "single"
                    "--checksum" "xxhash"
                    "--features" "${lib.concatStringsSep "," [ "block-group-tree" ]}"
                    "--force"
                  ];
                  subvolumes = {
                    "root" = {
                      mountpoint = "/";
                      mountOptions = lib.optionals allowDiscards [ "discard=async" ];
                    };
                    "var" = {
                      mountpoint = "/var";
                      mountOptions = [
                        "nodev"
                        "nosuid"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                    "stash" = {
                      mountpoint = "/stash";
                      mountOptions = [
                        "nodev"
                        "nosuid"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                    "nix" = {
                      mountpoint = "/nix";
                      mountOptions = [
                        "noatime"
                        "nodev"
                        "nosuid"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                    "tmp" = {
                      mountpoint = "/tmp";
                      mountOptions = [
                        "nodev"
                        "nosuid"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                  };
                };
              };
            };
          };
        };
      };
    } // zfsDevices;
    zpool = {
      jellicent-storage = mkZpool {
        mode = {
          topology = {
            type = "topology";
            vdev = [
              {
                mode = "mirror";
                # Looks like there is [some assumptions] on how members are
                # expressed so we gotta give absolute device paths:
                #
                # [some assumptions]: https://github.com/nix-community/disko/blob/ff3568858c54bd306e9e1f2886f0f781df307dff/lib/types/zpool.nix#L238
                members = [
                  "/dev/disk/by-partlabel/${hostId}-zpool-storage-1"
                  "/dev/disk/by-partlabel/${hostId}-zpool-storage-2"
                ];
              }
            ];
          };
        };
        rootFsOptions = {
          acltype = "posix";
          aclmode = "passthrough";
          atime = "on";
          compression = "lz4";
          "com.sun:auto-snapshot" = "false";
          encryption = "on";
          keyformat = "passphrase";
          keylocation = "file://${zfsKeysDir}/zpool-${hostId}-storage.key";
          # Use legacy since we'll use the fileSystems option to mount the zfs
          # datasets (see note in `boot.zfs.extraPools`):
          mountpoint = "legacy";
          relatime = "on"; # effective when atime=on
          xattr = "sa";
        };
        options = {
          ashift = "12";
          "feature@lz4_compress" = "enabled";
          "feature@raidz_expansion" = "enabled";
        };
        datasets =
        let
          homeDatasets = lib.pipe familyUsers [
            (builtins.concatMap mkHomeDatasets)
            builtins.listToAttrs
          ];
          mkHomeDatasets = user: [
            (lib.nameValuePair "home/${user}" fsCfg)
            (lib.nameValuePair "home/${user}/syncthing" (fsCfg // { options.snapdir = "hidden"; }))
          ];
          fsCfg = {
            type = "zfs_fs";
            options."com.sun:auto-snapshot" = "true";
          };
        in
        homeDatasets // {
          goinfre = {
            type = "zfs_fs";
            options.recordsize = "1M";
            options."com.sun:auto-snapshot" = "true";
          };
          home = {
            type = "zfs_fs";
            options.recordsize = "16K";
            options."com.sun:auto-snapshot" = "true";
            options.devices = "off";
            options.setuid = "off";
          };
        };
      };
    };
  };

  boot.initrd = {
    luks.devices = {
      "${hostId}-system" = (luksSettings { isSSD = true; }) // {
        device = self.lib.diskPart 3 nvmeSSD;
        keyFileTimeout = 30;
      };
    };
    supportedFilesystems.btrfs = true;
  };
  boot.supportedFilesystems.zfs = true;
  boot.zfs.forceImportRoot = false;

  clan-destiny.services.smartd = {
    enable = true;
    hdds = builtins.attrValues hddIdsByBay;
  };

  clan-destiny.fsflip.zfs.datasets."${hostId}-storage/backups/home" = {
    options = {
      mountpoint = "none";
      recordsize = "128K";
      "com.sun:auto-snapshot" = "false";
    };
  };

  fileSystems =
  let
    jellicentSystemVolume = { name, options ? [ ] }: {
      device = "/dev/mapper/${hostId}-system";
      fsType = "btrfs";
      options =
        [ "subvol=${name}" ]
        ++ options
        ++ lib.optionals allowDiscards [ "discard=async" ];
    };
    homeMounts = lib.pipe familyUsers [
      (builtins.concatMap mkHomeMount)
      builtins.listToAttrs
    ];
    mkHomeMount = user: [
      {
        name = "/stash/home/${user}";
        value = {
          device = "${hostId}-storage/home/${user}";
          fsType = "zfs";
        };
      }
      {
        name = "/stash/home/${user}/syncthing";
        value = {
          device = "${hostId}-storage/home/${user}/syncthing";
          fsType = "zfs";
        };
      }
    ];
  in
  homeMounts // {
    "/" = jellicentSystemVolume {
      name = "root";
    };
    "/boot" = {
      device = self.lib.diskPart 1 nvmeSSD;
      fsType = "vfat";
      options = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
    };
    ${zfsKeysDir} = {
      device = diskPart 1 keyDrive;
      fsType = "vfat";
      options = [ "ro" "umask=077" ];
      # Note sure we really need that in stage-1, since scylla-goinfre only
      # hosts data, and not something needed by the system, but it will at
      # least make sure it's mounted when it's time to open scylla-goinfre.
      neededForBoot = true;
    };
    "/var" = jellicentSystemVolume {
      name = "var";
      options = [ "nodev" "nosuid" ];
    };
    "/stash" = jellicentSystemVolume {
      name = "stash";
      options = [ "nodev" "nosuid" ];
    };
    "/nix" = jellicentSystemVolume {
      name = "nix";
      options = [ "noatime" "nodev" "nosuid" ];
    };
    "/tmp" = jellicentSystemVolume {
      name = "tmp";
      options = [ "nodev" "nosuid" ];
    };
    "/stash/goinfre" = {
      device = "${hostId}-storage/goinfre";
      fsType = "zfs";
    };
    "/stash/home" = {
      device = "${hostId}-storage/home";
      fsType = "zfs";
    };
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    ({
      device = self.lib.diskPart 2 nvmeSSD;
      randomEncryption = {
        inherit allowDiscards;
        enable = true;
      };
    } // lib.optionalAttrs allowDiscards {
      discardPolicy = "both";
    })
  ];
}
