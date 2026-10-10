# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, self, ... }:
let
  inherit (self.lib) diskById;

  cfg = config.clan-destiny.services.smartd;

  hddOptions = lib.concatStringsSep " " [
    # Standard health checks: SMART status (-H), prefail/usage attribute changes
    # (-f), self-test log (-l selftest), error log (-l error), and the pending
    # / offline-uncorrectable sector counters (-C 197, -U 198). Equivalent to
    # turning on most of the basic monitoring at once.
    "-a"

    # Don't spin a sleeping disk up just to poll SMART. `standby` skips checks
    # when the drive is in SLEEP or STANDBY mode; the `,q` suffix suppresses
    # the "device in standby, skipping" log line so the journal stays quiet.
    "-n standby,q"

    # SCT Error Recovery Control: cap on-drive read/write recovery at 7.0s
    # (timeouts are in deciseconds, so 70 = 7s for both reads and writes).
    # Critical on RAID/ZFS members: without ERC a drive can spend 2+ minutes
    # internally retrying a marginal sector, during which the controller may
    # decide the drive has fallen off the bus and ZFS may stall. With ERC the
    # drive returns an error quickly and ZFS rebuilds the block from parity.
    # Drives without SCT support log a one-time warning and ignore this.
    "-l scterc,70,70"

    # Enable the drive's Automatic Offline Test on startup. Lets the firmware
    # run background data collection / surface scans during idle time.
    "-o on"

    # Enable Attribute Autosave on startup. Tells the drive to persist SMART
    # attribute updates across power cycles instead of holding them in RAM.
    "-S on"

    # Temperature monitoring: track 4°C swings, log at INFO when temp reaches
    # 45°C, log at CRIT (and email) at 55°C. ST4000VN* IronWolfs spec a max
    # operating temperature of ~70°C, so 45/55 leaves comfortable headroom.
    "-W 4,45,55"

    # Self-test schedule. The regex matches against a synthesized
    # `T/MM/DD/d/HH` timestamp (T=test type, MM=month, DD=day-of-month,
    # d=day-of-week 1=Mon..7=Sun, HH=hour). `S/../../1/02` = Short test on
    # any month/day-of-month, day-of-week 1 (Monday), at 02:00. The `:012c`
    # suffix is a hex offset in seconds added to each successive device, so
    # multiple HDDs on the same machine stagger by 0x012c = 300s = 5 min
    # (drive 1 starts at 02:00, drive 2 at 02:05, etc.). Long tests are not
    # scheduled here — periodic full-surface read coverage is provided by
    # `services.zfs.autoScrub` on hosts where it matters.
    "-s S/../../1/02:012c"
  ];

  # Directives applied to anything DEVICESCAN catches that wasn't explicitly
  # listed in `cfg.hdds`. Targets SATA SSDs and NVMe drives, so the HDD-only
  # options (`-l scterc`, `-n standby`) are dropped and temperature thresholds
  # are raised — most SSD drives spec'd to ~70-85°C run noticeably hotter than
  # spinning HDDs under load.
  defaultOptions = lib.concatStringsSep " " [
    "-a"                   # see hddOptions
    "-o on"                # see hddOptions
    "-S on"                # see hddOptions
    "-W 4,55,65"           # higher thresholds for SSDs/NVMe
    "-s S/../../4/03"      # short test Thursday 03:00 (different day from HDDs)
  ];
in
{
  options.clan-destiny.services.smartd = {
    enable = lib.mkEnableOption "smartd SMART monitoring";

    hdds = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "ata-ST4000VN008-2DR166_ZDH3BBFN" ];
      description = ''
        `/dev/disk/by-id/` names (without the prefix) of spinning HDDs.
        These get an HDD-tuned option string with SCT ERC, standby skip, and
        a staggered short-test schedule. Anything not listed here is caught
        by DEVICESCAN with the milder default option string (suitable for
        SATA SSDs and NVMe).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.smartmontools ];

    services.smartd = {
      enable = true;
      autodetect = true;
      defaults.autodetected = defaultOptions;
      notifications.mail = {
        enable = true;
        sender = "root";
        recipient = "root";
      };
      devices = map (id: {
        device = diskById id;
        options = hddOptions;
      }) cfg.hdds;
    };
  };
}
