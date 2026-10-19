# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  ...
}:
let
  cfg = config.clan-destiny.batteryChargeLimit;

  rule = lib.concatStringsSep ", " (
    [
      ''ACTION=="add"''
      ''SUBSYSTEM=="power_supply"''
      ''ATTR{type}=="Battery"''
    ]
    # Start before end: firmware that validates the pair rejects an end that
    # lands below the stored start.
    ++ lib.optional (
      cfg.startPercent != null
    ) ''ATTR{charge_control_start_threshold}="${toString cfg.startPercent}"''
    ++ [
      ''ATTR{charge_control_end_threshold}="${toString cfg.stopPercent}"''
    ]
  );
in
{
  options.clan-destiny.batteryChargeLimit = {
    enable = lib.mkEnableOption ''
      a charge limit on every battery of this machine, re-applied whenever the
      kernel announces one
    '';

    stopPercent = lib.mkOption {
      description = ''
        The charge level where charging stops.

        Hardware that takes a free percentage honours the value as written.
        Apple Silicon with modern firmware does not: its SMC exposes a flag
        rather than a level, so its driver turns every value from 10 to 95 into
        a fixed 80 and treats anything above 95 as no limit at all. A read of
        the attribute then reports 80, whatever was written.
      '';
      type = lib.types.ints.between 1 100;
      default = 80;
    };

    startPercent = lib.mkOption {
      description = ''
        The charge level where charging starts again, or null on hardware whose
        driver computes it. Apple Silicon is the second kind: the driver derives
        the start threshold as `stopPercent - 5` and accepts none of its own, so
        a write would be pointless there.
      '';
      type = with lib.types; nullOr (ints.between 1 100);
      default = null;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.startPercent == null || cfg.startPercent < cfg.stopPercent;
        message = ''
          clan-destiny.batteryChargeLimit: startPercent (${toString cfg.startPercent})
          must stay below stopPercent (${toString cfg.stopPercent}).
        '';
      }
    ];

    services.udev.extraRules = "${rule}\n";

    # A resume replays the rules instead of repeating their values: on hardware
    # that drops the thresholds across a suspend, this is the only other moment
    # they have to be written.
    powerManagement.resumeCommands = ''
      ${config.systemd.package}/bin/udevadm trigger \
        --subsystem-match=power_supply --action=add
    '';
  };
}
