# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.gaming;
  numa = cfg.numaIsolation;

  # GameMode start/end hooks for `numaIsolation`. While a game runs, confine the
  # rest of the user session (KWin, Plasma, Sunshine, Steam, pipewire, ...) to
  # the housekeeping CPUs, so the dedicated `games.slice` -- pinned to the
  # GPU-local NUMA node -- owns its cores alone; release them again on exit.
  # These are *runtime* cgroup properties, so a logout/reboot also clears them.
  # Failures are non-fatal (e.g. before the cpuset delegation below takes effect
  # at the next login) so a game still launches if isolation can't be applied.
  gamesIsolate = pkgs.writeShellApplication {
    name = "clan-destiny-games-isolate";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      # Only confine the session when a game is actually placed in games.slice
      # (launched via `systemd-run --user --slice=games.slice ...`). games.slice
      # is populated before the inner gamemoderun fires this hook, so the check is
      # race-free. Without this guard a game still living in app.slice would be
      # clamped onto the housekeeping node -- the inverse of the intent.
      tasks=$(systemctl --user show games.slice -p TasksCurrent --value 2>/dev/null || true)
      if ! [ "$tasks" -ge 1 ] 2>/dev/null; then
        echo "games-isolate: games.slice is empty (game not launched into it); not confining the session" >&2
        exit 0
      fi
      for slice in app.slice session.slice background.slice; do
        systemctl --user set-property --runtime "$slice" \
          AllowedCPUs=${numa.housekeepingCPUs} \
          || echo "games-isolate: could not confine $slice to ${numa.housekeepingCPUs}" >&2
      done
    '';
  };
  gamesRestore = pkgs.writeShellApplication {
    name = "clan-destiny-games-restore";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      for slice in app.slice session.slice background.slice; do
        systemctl --user set-property --runtime "$slice" \
          AllowedCPUs=${numa.housekeepingCPUs},${numa.gameCPUs} \
          || echo "games-restore: could not give $slice its cores back" >&2
      done
    '';
  };

  # Launch whatever follows inside the dedicated `games.slice`, so the NUMA
  # pinning from `numaIsolation` (and the GameMode isolate/restore hooks) apply.
  # Steam's gamescope session is the only launcher that can be told to enter the
  # slice via a plain launch option (see the `systemd.user.slices.games` comment
  # below); for Heroic/Lutris/etc. set this as the "wrapper command", e.g.:
  #   clan-destiny-games-run gamescope -W 2560 -H 1440 -f --mangoapp -- gamemoderun
  # When `numaIsolation` is off, games.slice isn't a declared unit, so we just
  # exec the command directly -- the wrapper stays a no-op rather than spawning
  # an unconfigured transient slice. Ask the manager for the LoadState instead
  # of `systemctl cat`: the latter reads the unit file locally, and launchers
  # running in an FHS env (Heroic, Lutris) don't see the host's /etc/systemd.
  gamesRun = pkgs.writeShellApplication {
    name = "clan-destiny-games-run";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      load_state=$(systemctl --user show games.slice -p LoadState --value 2>/dev/null || true)
      if [ "$load_state" = "loaded" ]; then
        exec systemd-run --user --slice=games.slice --scope -- "$@"
      fi
      echo "games-run: games.slice not configured; running without NUMA isolation" >&2
      exec "$@"
    '';
  };
in
{
  options.clan-destiny.gaming = {
    enable = lib.mkEnableOption "the Lutris/Steam gaming stack with Gamescope and GameMode";
    users = lib.mkOption {
      description = "Users to add to the `gamemode` group so GameMode can renice their games.";
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = [ "kal" ];
    };
    numaIsolation = {
      enable = lib.mkEnableOption ''
        dynamically reserving a NUMA node for games while one runs, via GameMode
        hooks. The game is launched into a dedicated `games.slice` pinned to
        `gameCPUs` + `memoryNode`, and the rest of the user session is confined
        to `housekeepingCPUs` for the duration (restored on exit). Pick the node
        local to the GPU -- `cat /sys/class/drm/renderD*/device/numa_node` -- so
        the game's CPUs, memory and GPU share a node and avoid cross-node hops.
        This also delegates the `cpuset` cgroup controller to the user manager
        (needed for the per-slice pinning), which only takes effect after the
        next login'';
      gameCPUs = lib.mkOption {
        description = ''
          CPU list (cpuset syntax, e.g. "8-15,24-31") of the GPU-local NUMA node
          to dedicate to games. Read it off `lscpu` ("NUMA node<N> CPU(s):") for
          the node whose number matches the GPU's `numa_node`.
        '';
        type = lib.types.nonEmptyStr;
        example = "8-15,24-31";
      };
      housekeepingCPUs = lib.mkOption {
        description = ''
          CPU list for everything that is *not* the game -- the other NUMA
          node(s). The user session (app/session/background slices) is confined
          here while a game runs. Normally the complement of `gameCPUs`.
        '';
        type = lib.types.nonEmptyStr;
        example = "0-7,16-23";
      };
      memoryNode = lib.mkOption {
        description = ''
          NUMA memory node the games slice allocates from (cpuset.mems syntax),
          i.e. the GPU-local node matching `gameCPUs` -- usually a single number.
        '';
        type = lib.types.nonEmptyStr;
        example = "1";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Unfree names pulled in by the gaming stack (matched by `lib.getName`). The
    # system predicate also covers home-manager's `home.packages` (home-kal.nix
    # copies `nixpkgs.config` in), but everything here is system-level.
    clan-destiny.nixpkgs.unfreePredicates = [
      "steam"
      "steam-unwrapped"
      "steam-original"
      "steam-run"
      "proton-ge-bin"
    ];

    programs.steam = {
      enable = true; # also turns on hardware.graphics + 32-bit support
      gamescopeSession.enable = true; # adds a "Steam (gamescope)" session
      extraCompatPackages = [ pkgs.proton-ge-bin ];
      remotePlay.openFirewall = false; # we stream via Sunshine, not Steam Remote Play
    };
    programs.gamescope = {
      enable = true;
      # Keep this off. With `gamescopeSession.enable` + `capSysNice`,
      # programs.steam installs a *setuid* bwrap wrapper (see
      # nixpkgs nixos/modules/programs/steam.nix, "needed or steam fails"),
      # but nixpkgs builds bubblewrap WITHOUT setuid support, so launching
      # Steam dies immediately with:
      #   bwrap: setuid use of bubblewrap is not supported in this build
      # (the only code path that prints that message). capSysNice also gives
      # gamescope `cap_sys_nice+pie` -- the inheritable bit leaks CAP_SYS_NICE
      # down the process tree, which is what makes a non-setuid bwrap unusable
      # here too. Turning it off drops both problems; the compositor just runs
      # at normal scheduling priority instead of realtime.
      capSysNice = false;
    };
    programs.gamemode = {
      enable = true;
      enableRenice = true;
      # NUMA isolation hooks: confine the user session to the housekeeping CPUs
      # while a game is in GameMode, and restore on exit. See
      # `clan-destiny.gaming.numaIsolation`.
      settings = lib.optionalAttrs numa.enable {
        custom = {
          start = lib.getExe gamesIsolate;
          end = lib.getExe gamesRestore;
        };
      };
    };

    # NUMA isolation (clan-destiny.gaming.numaIsolation): delegate the `cpuset`
    # controller to user managers so the GameMode hooks above (and the games
    # slice below) can pin/confine user slices at runtime -- the default
    # delegated set is `cpu io memory pids`, without `cpuset`. Takes effect on
    # the next login (the user manager re-reads its Delegate set).
    systemd.services."user@" = lib.mkIf numa.enable {
      overrideStrategy = "asDropin";
      serviceConfig.Delegate = "cpu cpuset io memory pids";
    };

    # The slice games run in: a sibling of app/session/background (so it is NOT
    # clamped when those get confined to the housekeeping CPUs), pinned to the
    # GPU-local node's CPUs + memory. Launch a game into it, e.g. as a Steam
    # launch option:
    #   systemd-run --user --slice=games.slice --scope -- \
    #     gamescope -W 2560 -H 1440 -f --mangoapp -- gamemoderun %command%
    systemd.user.slices.games = lib.mkIf numa.enable {
      description = "Games pinned to the GPU-local NUMA node";
      sliceConfig = {
        AllowedCPUs = numa.gameCPUs;
        AllowedMemoryNodes = numa.memoryNode;
      };
    };

    environment.systemPackages = with pkgs; [
      lutris
      heroic # GOG/Epic launcher (DRM-free titles, e.g. a GOG copy of BG3)
      mangohud
      protonup-qt
      gamesRun # `clan-destiny-games-run`: launch a game into games.slice
    ];

    # Explicit (programs.steam already forces this on) -- 32-bit Mesa for
    # Lutris/Wine titles on the RX 9070.
    hardware.graphics.enable32Bit = true;

    # `programs.gamemode` creates the `gamemode` group (dynamic GID) but adds no
    # users; membership is what lets gamemoded (CAP_SYS_NICE) renice games.
    users.users = lib.genAttrs cfg.users (_: { extraGroups = [ "gamemode" ]; });

    # Lutris's FHS env bundles openldap (libldap, for Wine's wldap32) as both
    # 64- and 32-bit. The 32-bit build isn't on cache.nixos.org (Hydra doesn't
    # cache the pkgsi686Linux set), so it builds from source here -- and its
    # check phase (slapd tests) fails. Disable the tests, but ONLY for the i686
    # build: the 64-bit openldap *is* cached and is a transitive dependency of
    # Plasma (plasma-workspace -> kwallet -> gpgmepp -> gpgme -> gnupg ->
    # openldap), so a global override would bust its cache and rebuild all of
    # KDE. The tests exercise slapd, which we don't use; we only need the client
    # lib.
    nixpkgs.overlays = [
      (_final: prev:
        lib.optionalAttrs prev.stdenv.hostPlatform.isi686 {
          openldap = prev.openldap.overrideAttrs (_: { doCheck = false; });
        })
    ];
  };
}
