# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ lib, self, ... }:
let
  inherit (self.lib) diskById diskPart;

  sataSSD = diskById "ata-Samsung_SSD_850_EVO_mSATA_250GB_S33GNX0H807540M";

  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Discard/TRIM_support_for_solid_state_drives_(SSD)
  # https://wiki.archlinux.org/title/Dm-crypt/Specialties#Disable_workqueue_for_increased_solid_state_drive_(SSD)_performance
  #
  # Turn those two to true on bare-metal, we're ok with the security
  # implications:
  allowDiscards = true;
  bypassWorkqueues = true;

  luksSettings = {
    inherit allowDiscards bypassWorkqueues;
    keyFileSize = 4096;
    keyFile = diskById "usb-SanDisk_Cruzer_Fit_4C530001060826110073-0:0";
  };
in
{
  # Do not let Disko manage fileSystems.* config for NixOS.
  disko.enableConfig = false;

  disko.devices = {
    disk = {
      system = {
        type = "disk";
        device = sataSSD;
        content = {
          type = "gpt";
          partitions = {
            # 2 MiB BIOS boot partition — grub-install embeds core.img here.
            biosBoot = {
              priority = 1;
              size = "2M";
              type = "EF02";
              label = "jaguar-bios";
            };
            ESP = {
              priority = 2;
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
              priority = 3;
              size = "8G";
              content = {
                type = "swap";
                randomEncryption = true;
              };
            };
            luks = {
              priority = 4;
              size = "100%";
              label = "jaguar-luks-system";
              content = {
                name = "jaguar-system";
                type = "luks";
                settings = luksSettings;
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
                        "noatime"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                    "stash" = {
                      mountpoint = "/stash";
                      mountOptions = [
                        "nodev"
                        "nosuid"
                        "noatime"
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
                        "noatime"
                      ] ++ lib.optionals allowDiscards [ "discard=async" ];
                    };
                  };
                };
              };
            };
          };
        };
      };
    };
  };

  boot.initrd = {
    luks.devices."jaguar-system" = luksSettings // {
      device = diskPart 4 sataSSD;
      keyFileTimeout = 30;
    };
    supportedFilesystems.btrfs = true;
  };

  clan-destiny.services.smartd.enable = true;

  fileSystems =
  let
    jaguarSystemVolume = { name, options ? [ ] }: {
      device = "/dev/mapper/jaguar-system";
      fsType = "btrfs";
      options =
        [ "subvol=${name}" ]
        ++ options
        ++ lib.optionals allowDiscards [ "discard=async" ];
    };
  in
  {
    "/" = jaguarSystemVolume {
      name = "root";
    };
    "/boot" = {
      device = diskPart 2 sataSSD;
      fsType = "vfat";
      options = [ "umask=077" ] ++ lib.optionals allowDiscards [ "discard" ];
    };
    "/var" = jaguarSystemVolume {
      name = "var";
      options = [ "nodev" "nosuid" ];
    };
    "/stash" = jaguarSystemVolume {
      name = "stash";
      options = [ "nodev" "nosuid" ];
    };
    "/nix" = jaguarSystemVolume {
      name = "nix";
      options = [ "noatime" "nodev" "nosuid" ];
    };
    "/tmp" = jaguarSystemVolume {
      name = "tmp";
      options = [ "nodev" "nosuid" ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    ({
      device = diskPart 3 sataSSD;
      randomEncryption = {
        inherit allowDiscards;
        enable = true;
      };
    } // lib.optionalAttrs allowDiscards {
      discardPolicy = "both";
    })
  ];
}
