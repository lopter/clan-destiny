# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan-destiny.services.rasdaemon;

  # Compiled into rasdaemon. It lives under the StateDirectory that the nixpkgs
  # module sets up, and is created, with empty tables, when the daemon starts.
  database = "/var/lib/rasdaemon/ras-mc_event.db";

  stateDirectory = "rasdaemon-notify";

  # Mails the mc_event rows that appeared since the last run. mc_event.id is an
  # INTEGER PRIMARY KEY (rasdaemon ras-record.c), so it serves as a high-water
  # mark that survives reboots.
  #
  # This polls the database rather than using rasdaemon's own MC_CE_TRIGGER
  # hook, which is unsuitable for notifications on two counts: run_trigger()
  # waitpid()s on the child (rasdaemon-1.0.0 core/trigger.c:36-39), so handing
  # off to an MTA there stalls the daemon's event loop, and it fires once per
  # event, so a DIMM producing a storm of errors would produce a storm of mail.
  notify = pkgs.writeShellApplication {
    name = "rasdaemon-notify";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.mailutils
      pkgs.sqlite
    ];
    text = ''
      DB=${database}
      STATE=/var/lib/${stateDirectory}/last-id

      # rasdaemon creates this with empty tables when it starts, so the guard
      # only covers the window before it has ever run.
      [[ -r "$DB" ]] || exit 0

      LAST="$(cat "$STATE" 2>/dev/null || true)"
      [[ "$LAST" =~ ^[0-9]+$ ]] || LAST=0

      HIGH="$(sqlite3 -readonly "$DB" 'SELECT COALESCE(MAX(id), 0) FROM mc_event;')"
      (( HIGH > LAST )) || exit 0

      EVENTS="$(sqlite3 -readonly -header -column "$DB" "
        SELECT timestamp, err_type, err_count, label, mc,
               top_layer AS csrow, middle_layer AS channel,
               printf('0x%x', address) AS address,
               printf('0x%x', syndrome) AS syndrome, err_msg
          FROM mc_event WHERE id > $LAST ORDER BY id;")"

      # Put the severity in the subject line: an uncorrected, fatal or deferred
      # error wants reading now, a corrected one can wait. rasdaemon writes
      # these exact strings (rasdaemon-1.0.0 events/ras-mc-handler.c:244-257).
      if [[ -n "$(sqlite3 -readonly "$DB" "SELECT 1 FROM mc_event
             WHERE id > $LAST AND err_type IN ('Uncorrected', 'Fatal', 'Deferred')
             LIMIT 1;")" ]]; then
        SUBJECT="UNCORRECTED memory error on ${config.networking.hostName}"
      else
        SUBJECT="$(( HIGH - LAST )) corrected memory error event(s) on ${config.networking.hostName}"
      fi

      # Mail before recording the high-water mark: if the MTA is down the unit
      # fails, systemd logs it, and the next run retries these same rows rather
      # than dropping them.
      {
        printf 'rasdaemon recorded %s new memory error event(s) on %s.\n\n' \
          "$(( HIGH - LAST ))" "${config.networking.hostName}"
        printf '%s\n\n' "$EVENTS"
        printf -- '-- \n'
        printf 'csrow and channel are EDAC layer indices, not slot names; set\n'
        printf 'hardware.rasdaemon.labels to map them onto silkscreened slots.\n'
        printf 'A non-empty err_msg means the decode was incomplete and the\n'
        printf 'location may be wrong -- amd64_edac, for one, reports csrow 0\n'
        printf 'channel 0 whenever MCA_SYND is invalid.\n'
      } | mail -s "$SUBJECT" "${cfg.notifications.recipient}"

      printf '%s\n' "$HIGH" >"$STATE"
    '';
  };
in
{
  options.clan-destiny.services.rasdaemon = {
    enable = lib.mkEnableOption "rasdaemon, the RAS logging daemon, for machines with ECC memory";

    pageCEAction = lib.mkOption {
      type = lib.types.enum [
        "off"
        "account"
        "soft"
        "hard"
        "soft-then-hard"
      ];
      default = "account";
      description = ''
        What rasdaemon does with a page that exceeds `PAGE_CE_THRESHOLD`
        corrected errors within `PAGE_CE_REFRESH_CYCLE` (50 per 24h by default).

        `account` keeps the per-page bookkeeping, and its "exceeded threshold"
        log line, without retiring anything: a single page collecting errors
        steadily is a failing cell, which is a different diagnosis from errors
        scattered across addresses by a marginal DRAM timing, and that
        distinction is lost if the page is quietly offlined. `off` skips the
        bookkeeping altogether (rasdaemon-1.0.0 actions/ras-page-isolation.c:506).

        Beware that leaving this unset is *not* the same as leaving rasdaemon
        alone: both its compiled-in default (actions/ras-page-isolation.c:88)
        and the `PAGE_CE_ACTION` in the sysconfig file it ships are `soft`, so
        setting this is the only way to stop it retiring pages. `journalctl -u
        rasdaemon` reports the value in effect as "Page offline choice on
        Corrected Errors is ...".
      '';
    };

    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        ROW_CE_ACTION = "off";
        CPU_ISOLATION_ENABLE = "no";
      };
      description = ''
        Further rasdaemon tunables, named as they would be in
        `/etc/sysconfig/rasdaemon`.

        This exists because {option}`hardware.rasdaemon.config` has no effect.
        That option writes `/etc/sysconfig/rasdaemon`, but rasdaemon reads its
        defaults from `RASDAEMON_ENV`, a path baked into its own output
        (`$prefix/etc/sysconfig/rasdaemon`, rasdaemon-1.0.0 meson.build:498 and
        core/rasdaemon.c:36,160), so the file under `/etc` is never consulted --
        and the nixpkgs module also omits the `EnvironmentFile=` line that
        upstream's unit carries, so it is not picked up that way either.

        The unit environment does win, because that config file is applied with
        `setenv(key, value, 0)` -- overwrite disabled -- so it never clobbers a
        variable that is already set (core/ras-env.c:107). Note the adjacent
        "Skipping ... already set" log line is unreachable, since `setenv`
        returns success when it declines to overwrite; confirm an override took
        effect from the daemon's own startup log instead.
      '';
    };

    notifications = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Periodically mail the memory error events rasdaemon has newly
          recorded. Without this, errors are only visible by running
          `ras-mc-ctl dimm --error-count` by hand.
        '';
      };

      recipient = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "root";
        description = ''
          Who to mail. `root` is delivered through
          {option}`clan-destiny.postfix-relay`, as smartd's notifications are.
        '';
      };

      onCalendar = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "*:0/15";
        description = ''
          `OnCalendar` expression deciding how often to look for new events.

          Corrected errors are a trend to watch rather than something to react
          to within seconds, so the default is a quarter-hourly digest. An
          uncorrectable error usually ends in a machine check panic, which no
          interval can outrun; the timer is `Persistent`, so those are reported
          once the machine is back up.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.notifications.enable -> config.services.postfix.enable;
        message = ''
          clan-destiny.services.rasdaemon.notifications is enabled on
          ${config.networking.hostName}, but it has no local MTA to hand mail
          to because services.postfix is disabled. Either enable
          clan-destiny.postfix-relay, or set
          clan-destiny.services.rasdaemon.notifications.enable = false.
        '';
      }
    ];

    hardware.rasdaemon.enable = true;

    systemd.services.rasdaemon.environment = {
      PAGE_CE_ACTION = cfg.pageCEAction;
    }
    // cfg.environment;

    systemd.services.rasdaemon-notify = lib.mkIf cfg.notifications.enable {
      description = "Mail newly recorded memory error events";
      after = [
        "postfix.service"
        "rasdaemon.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe notify;
        StateDirectory = stateDirectory;
      };
    };

    systemd.timers.rasdaemon-notify = lib.mkIf cfg.notifications.enable {
      description = "Check for newly recorded memory error events";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.notifications.onCalendar;
        # Catch up after downtime, so events recorded just before a crash still
        # get mailed once the machine is back.
        Persistent = true;
        RandomizedDelaySec = "2m";
        Unit = "rasdaemon-notify.service";
      };
    };
  };
}
