# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The PAM services that check a password with pam_unix for a network service.
#
# The services of a host share one pam_faillock tally, thus failed logins on
# one service also lock the user out of the others on this host. Each host has
# its own tally.
#
# pam_faillock creates a tally file with the mode 0660, and cannot give it to
# the user that it counts without `CAP_CHOWN`. The directory is setgid, thus
# each file gets the group of the directory, and each account that runs a
# service is a member of it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan-destiny.pam;
  inherit (cfg.faillock) dir group;
  inherit (config.lib.clan-destiny) usergroups;

  pamModule = name: "${pkgs.pam}/lib/security/${name}.so";

  faillock =
    phase:
    "${pamModule "pam_faillock"} ${phase} "
    + "dir=${dir} "
    + "deny=${toString cfg.faillock.deny} "
    + "unlock_time=${toString cfg.faillock.unlockTimeSec}";

  succeedIf = condition: "${pamModule "pam_succeed_if"} ${condition} quiet";

  # Use `[success=1 default=bad]`, not `sufficient`, on the password module.
  # `sufficient` ends the stack on success and skips `authsucc`, so a
  # successful login would not clear the tally. This is the stack of
  # pam_faillock(8).
  #
  # A `requisite` check refuses the user before pam_unix runs, thus it
  # records no failure.
  mkStack =
    service:
    lib.concatLines (
      [ "auth required ${faillock "preauth"}" ]
      ++ lib.optionals (service.requireGroup != null) [
        "auth requisite ${succeedIf "user ingroup ${service.requireGroup}"}"
      ]
      ++ lib.optionals (service.requireUser != null) [
        "auth requisite ${succeedIf "user = ${service.requireUser}"}"
      ]
      ++ [
        "auth [success=1 default=bad] ${pamModule "pam_unix"}"
        "auth [default=die] ${faillock "authfail"}"
        "auth sufficient ${faillock "authsucc"}"
        "auth required ${pamModule "pam_deny"}"
        "account required ${pamModule "pam_unix"}"
      ]
    );

  services = lib.attrValues cfg.passwordServices;
  serviceUsers = lib.unique (map (service: service.user) services);
  serviceUnits = lib.unique (map (service: service.unit) services);

  passwordServiceOptions = {
    options = {
      user = lib.mkOption {
        description = ''
          The account of the process that calls PAM. It becomes a member of
          the group of the tally directory.
        '';
        type = lib.types.nonEmptyStr;
      };
      unit = lib.mkOption {
        description = ''
          The systemd service of that process, without the `.service` suffix.
          It gets write access to the tally directory, which
          `ProtectSystem = "strict"` would hide.
        '';
        type = lib.types.nonEmptyStr;
      };
      requireGroup = lib.mkOption {
        description = "When set, refuse a user that is not a member of it.";
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
      };
      requireUser = lib.mkOption {
        description = "When set, refuse any other user.";
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
      };
    };
  };
in
{
  options.clan-destiny.pam = {
    faillock = {
      deny = lib.mkOption {
        description = ''
          The number of failed logins, on all the services of this host
          together, that locks an account.
        '';
        type = lib.types.ints.positive;
        default = 5;
      };
      unlockTimeSec = lib.mkOption {
        description = "The duration of a lockout, in seconds.";
        type = lib.types.ints.positive;
        default = 900;
      };
      dir = lib.mkOption {
        description = ''
          The tally directory. It is on a tmpfs, thus a reboot clears the
          lockouts.
        '';
        type = lib.types.path;
        readOnly = true;
        default = "/run/clan-destiny-faillock";
      };
      group = lib.mkOption {
        description = "The group of the tally directory.";
        type = lib.types.nonEmptyStr;
        readOnly = true;
        default = "clan-destiny-faillock";
      };
    };

    passwordServices = lib.mkOption {
      description = ''
        The PAM services to create, by name. Each one checks the password
        with pam_unix and counts the failures in the tally of this host.
      '';
      type = lib.types.attrsOf (lib.types.submodule passwordServiceOptions);
      default = { };
    };
  };

  config = lib.mkIf (cfg.passwordServices != { }) {
    security.pam.services = lib.mapAttrs (_: service: {
      text = mkStack service;
    }) cfg.passwordServices;

    users.groups.${group}.gid = lib.mkForce usergroups.groups.${group}.gid;

    users.users = lib.genAttrs serviceUsers (_: {
      extraGroups = [ group ];
    });

    systemd.tmpfiles.rules = [ "d ${dir} 2770 root ${group} -" ];

    # Without write access, `authfail` records nothing and reports no error,
    # so the lockout does not work.
    systemd.services = lib.genAttrs serviceUnits (_: {
      serviceConfig.ReadWritePaths = [ dir ];
    });
  };
}
