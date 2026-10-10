# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Actually not using disko:
#
# > DANGER: Damage to the GPT partition table, first partition
# > (iBootSystemContainer), or the last partition (RecoveryOSContainer) could
# > result in the loss of all data and render the Mac unbootable and
# > unrecoverable without assistance from another computer! Do not use your
# > distro's automated partitioner or partitioning instructions!
#
# See: https://github.com/nix-community/nixos-apple-silicon/blob/main/docs/uefi-standalone.md#partitioning-and-formatting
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

  nvmeSSD = diskById "nvme-APPLE_SSD_AP1024Z_0ba01e018304aa3c";

  allowDiscards = true;
  bypassWorkqueues = true;

  # ZFS doesn't have hardware accelerated encryption on aarch64 so we'll use LUKS.
  luksSettings = {
    inherit allowDiscards bypassWorkqueues;
    keyFileSize = 4096;
    keyFileOffset = 68 * 1024;
    keyFile = "/dev/disk/by-id/usb-SanDisk_Cruzer_Fit_4C530001090616105200-0:0";
  };

  user = "kal";
in
{
  boot.initrd.supportedFilesystems.zfs = true;
  boot.initrd.luks.devices.straylight-system = luksSettings // {
    device = diskPart 7 nvmeSSD;
    keyFileTimeout = 30;
  };
  boot.supportedFilesystems.zfs = true;
  boot.zfs.devNodes = "/dev/disk/by-id";
  boot.zfs.forceImportRoot = false;

  clan-destiny.services.smartd.enable = true;

  fileSystems = {
    "/" = {
      device = "${hostId}-system/root";
      fsType = "zfs";
    };
    "/boot" = {
      device = diskPart 4 nvmeSSD;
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
    "/stash" = {
      device = "${hostId}-system/stash";
      fsType = "zfs";
    };
    "/stash/home/${user}" = {
      device = "${hostId}-system/home/${user}";
      fsType = "zfs";
    };
    "/stash/home/${user}/syncthing" = {
      device = "${hostId}-system/home/${user}/syncthing";
      fsType = "zfs";
    };
  };

  systemd.tmpfiles.rules = [
    "d /tmp 1777 root root 4w"
  ];

  swapDevices = [
    ({
      device = diskPart 6 nvmeSSD;
      randomEncryption = {
        inherit allowDiscards;
        enable = true;
      };
    } // lib.optionalAttrs allowDiscards {
      discardPolicy = "both";
    })
  ];
}
