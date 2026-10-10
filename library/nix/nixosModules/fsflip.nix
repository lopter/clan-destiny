# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  destiny-core' = self.inputs.destiny-core.packages.${system};

  cfg = config.clan-destiny.fsflip;
  enable = cfg.zfs.datasets != { };

  fsflip = lib.getExe destiny-core'.fsflip;

  # The on-disk config is a curated subset of `config.clan-destiny.fsflip` so
  # that the wire format stays stable as the module grows. Serialize an explicit
  # shape rather than the raw submodule config, which would carry `_module` and
  # break the Go side's DisallowUnknownFields.
  cfgJson = {
    inherit (cfg) destroyGracePeriod;
    zfs.datasets = lib.flip lib.mapAttrs expandedDatasets (_: d: {
      inherit (d)
        mountpoint
        destroyNow
        options
        inheritOptions
        unsetOptions
        ;
    });
  };
  cfgPath = builtins.toFile "fsflip.json" (builtins.toJSON cfgJson);

  absolutePathnameOption = lib.mkOptionType {
    name = "absolutePathname";
    check = x: lib.isString x && lib.substring 0 1 x == "/";
    merge = lib.mergeOneOption;
    description = "an absolute path";
  };

  # ZFS filesystems backed by a `fileSystems` entry, by their `<pool>/<dataset>`
  # device name. Used to assert against double-mounts, and to exclude existing
  # datasets from the parent-container auto-expansion below.
  legacyZfsDevices = lib.pipe config.fileSystems [
    (lib.filterAttrs (_: fs: fs.fsType == "zfs"))
    (lib.mapAttrsToList (_: fs: fs.device))
  ];

  # Parent-container auto-expansion. fsflip datasets are declared by their leaf
  # name only, but ZFS requires every intermediate ancestor dataset to exist.
  # Derive those ancestors here as pure `mountpoint = none` containers -- they can
  # never mount, so they can never shadow an existing directory (e.g. the
  # /stash/volumes dir living on the stash dataset) -- so the operator only
  # declares the leaf. `mountpoint = none` (rather than `canmount = off`) is
  # deterministic and, unlike canmount, is inherited, so any descendant created
  # under a container is unmountable by default too.
  #
  # SAFETY: never emit an entry for a dataset that already exists and is owned
  # elsewhere (e.g. `<pool>/stash`, mounted via a fileSystems entry) -- fsflip
  # would otherwise reconcile `mountpoint = none` onto it and unmount it on the
  # next boot. With `disko.enableConfig = false` every pre-existing dataset is mounted
  # through a fileSystems entry, so `legacyZfsDevices` is a complete view of them
  # and is excluded below. A dataset that exists but is neither declared here nor
  # in fileSystems would be mis-generated; that does not occur under the current
  # convention, but is the assumption to revisit if it ever changes.
  declaredNames = lib.attrNames cfg.zfs.datasets;

  # Strict ancestors of a dataset name, minus the pool root and the leaf itself:
  # "p/a/b/c" -> [ "p/a" "p/a/b" ].
  ancestorsOf =
    name:
    let
      parts = lib.splitString "/" name;
      n = lib.length parts;
    in
    lib.genList (i: lib.concatStringsSep "/" (lib.take (i + 2) parts)) (if n >= 2 then n - 2 else 0);

  # Ancestors that are neither already declared nor an existing (fileSystems-
  # managed) dataset: the containers fsflip must materialise.
  containerNames = lib.unique (
    lib.filter (name: !(lib.elem name declaredNames) && !(lib.elem name legacyZfsDevices)) (
      lib.concatMap ancestorsOf declaredNames
    )
  );

  containerDatasets = lib.genAttrs containerNames (_: {
    mountpoint = null;
    destroyNow = false;
    options.mountpoint = "none";
    inheritOptions = [ ];
    unsetOptions = [ ];
  });

  # Declared leaves win over generated containers (the filter keeps them disjoint;
  # the // order documents the intent). This expanded set is what `cfgJson`
  # serialises, so the on-disk config still lists every dataset fsflip touches.
  expandedDatasets = containerDatasets // cfg.zfs.datasets;

  nativeMounted = lib.filterAttrs (_: d: d.mountpoint != null) cfg.zfs.datasets;

  doubleMounted = lib.filter (name: lib.elem name legacyZfsDevices) (lib.attrNames nativeMounted);

  mountpointOwnerClash = lib.filter (
    name:
    let
      d = cfg.zfs.datasets.${name};
    in
    d.mountpoint != null && (d.options ? "mountpoint" || d.options ? "canmount")
  ) (lib.attrNames cfg.zfs.datasets);

  duplicateMountpoints =
    let
      mps = lib.mapAttrsToList (_: d: d.mountpoint) nativeMounted;
      counts = lib.foldl' (acc: mp: acc // { ${mp} = (acc.${mp} or 0) + 1; }) { } mps;
    in
    lib.filter (mp: counts.${mp} > 1) (lib.attrNames counts);
in
{
  options.clan-destiny.fsflip = {
    destroyGracePeriod = lib.mkOption {
      type = lib.types.str;
      default = "90d";
      example = "30d";
      description = ''
        How long `fsflip` waits, past a dataset's
        `net.clan-destiny.fsflip:deleted_at` date, before destroying it.

        Parsed by `fsflip`; a positive integer suffixed with `s`, `m` (minute),
        `h`, `d` (day) or `w` (week). Single fleet-wide value; no per-dataset
        override (use `destroyNow` to bypass it for one dataset).
      '';
    };

    zfs.datasets = lib.mkOption {
      default = { };
      description = ''
        ZFS filesystem datasets managed by `fsflip`, keyed by their
        fully-qualified `<pool>/<dataset>` name. `fsflip` never creates or
        destroys pools, and never manages ZFS volumes (zvols). Parents
        filesystem datasets are created automatically without mounting them and
        using canmount=off.

        A dataset must be mounted by exactly one owner: either this module
        (a non-null `mountpoint` + native ZFS auto-mount) or a hand-written
        `fileSystems` entry (`mountpoint = "legacy"`). Never both.
      '';
      example = lib.literalExpression ''
        {
          "jellicent-storage/volumes/backups" = {
            mountpoint = "/stash/volumes/backups";
            options.recordsize = "1M";
            options."com.sun:auto-snapshot" = "true";
          };
        }
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            mountpoint = lib.mkOption {
              type = lib.types.nullOr absolutePathnameOption;
              default = null;
              description = ''
                When non-null, `fsflip` owns the mount: it sets the ZFS
                `mountpoint` property to this path and `canmount=on`, mounts the
                dataset when it creates it, and lets `zfs-mount.service` mount it
                at boot.

                When null, `fsflip` leaves `mountpoint` and `canmount`
                completely untouched. Express the intent explicitly through
                `options`: `options.canmount = "off"` (or
                `options.mountpoint = "none"`) for a pure container dataset, or
                `options.mountpoint = "legacy"` for a dataset mounted by a
                `fileSystems` entry. `fsflip` does not rely on any parent
                dataset's mountpoint.
              '';
            };

            destroyNow = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Bypass `destroyGracePeriod` and destroy this dataset on the next
                reaper run (the timer). Requires
                `net.clan-destiny.fsflip:deleted_at` to also be set. The only
                sanctioned way to force an immediate destruction.
              '';
            };

            options = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = ''
                ZFS properties `fsflip` is authoritative for (the
                `zfs create -o`/`zfs set` map). Properties inherited from the
                pool root — notably `encryption`, `keyformat` and
                `keylocation` — must be omitted.

                Set `net.clan-destiny.fsflip:deleted_at` to an ISO 8601 date
                (`2026-06-22`) or RFC 3339 timestamp to schedule deletion.
                `fsflip` then, only on a reaper run (`--allow-destroy`):
                sets `canmount=noauto`, unmounts (non-fatal if busy), and
                destroys the dataset once `destroyGracePeriod` has elapsed past
                `deleted_at` (or immediately if `destroyNow = true`), refusing if
                the dataset has child datasets or clones.

                `fsflip` only ever sets the keys listed here; it never prunes a
                property merely because it is absent. To drop a property, name it
                in `inheritOptions` or `unsetOptions`.
              '';
            };

            inheritOptions = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = ''
                Properties to revert to their inherited/pool value
                (`zfs inherit <prop> <name>`). A no-op unless the property is
                currently set `local`/`received`. A property may not appear in
                both `options` and `inheritOptions`.
              '';
            };

            unsetOptions = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = ''
                Properties to remove (typically user properties); also
                `zfs inherit <prop> <name>`, which clears the local value. A
                no-op unless currently set `local`/`received`. A property may not
                appear in both `options` and `unsetOptions`.
              '';
            };
          };
        }
      );
    };
  };

  config = lib.mkIf enable {
    assertions = [
      {
        assertion = doubleMounted == [ ];
        message =
          "clan-destiny.fsflip: dataset(s) ${lib.concatStringsSep ", " doubleMounted} "
          + "have a non-null mountpoint but are also mounted by a fileSystems "
          + "entry (double-mount). Use mountpoint = null for fileSystems-owned "
          + "datasets.";
      }
      {
        assertion = mountpointOwnerClash == [ ];
        message =
          "clan-destiny.fsflip: dataset(s) ${lib.concatStringsSep ", " mountpointOwnerClash} "
          + "set a non-null mountpoint and also mountpoint/canmount in options "
          + "(two owners for one property). Drop them from options.";
      }
      {
        assertion = duplicateMountpoints == [ ];
        message =
          "clan-destiny.fsflip: mountpoint(s) ${lib.concatStringsSep ", " duplicateMountpoints} "
          + "are claimed by more than one dataset.";
      }
    ];

    environment.etc."clan-destiny-fsflip.json".source = cfgPath;

    # `fsflip` decides what to do from its context (NIXOS_ACTION, plus
    # IN_NIXOS_SYSTEMD_STAGE1 / /run/systemd/system for early-boot detection), so
    # no per-caller wiring is needed here.
    systemd.services.clan-destiny-fsflip = {
      description = "Create and mount fsflip-managed ZFS datasets";
      after = [ "zfs-import.target" ];
      before = [
        "zfs-mount.service"
        "local-fs.target"
        "shutdown.target"
      ];
      conflicts = [ "shutdown.target" ];
      wantedBy = [ "zfs.target" ];
      # Ordering this Before=local-fs.target requires DefaultDependencies=no: a
      # normal service implicitly gets After=sysinit.target, and sysinit.target is
      # After=local-fs.target, so the default deps would form an ordering cycle
      # (fsflip -> local-fs -> sysinit -> fsflip). This mirrors zfs-mount.service,
      # which runs before local-fs.target the same way. The shutdown ordering that
      # DefaultDependencies would otherwise add is restored above.
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${fsflip} --dry-run=false";
        # EX_TEMPFAIL: a transient condition is not a unit failure.
        SuccessExitStatus = 75;
      };
    };

    systemd.services.clan-destiny-fsflip-reap = {
      description = "Reconcile and reap (destroy) fsflip-managed ZFS datasets";
      after = [ "zfs-import.target" ];
      # Driven only by the timer: destruction happens only on timer ticks. No
      # RemainAfterExit, or the timer's `systemctl start` would be a no-op on a
      # still-active unit and never re-run it.
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${fsflip} --dry-run=false --allow-destroy";
        SuccessExitStatus = 75;
      };
    };

    systemd.timers.clan-destiny-fsflip = {
      description = "Periodically reconcile and reap fsflip-managed ZFS datasets";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnActiveSec = "12h";
        OnUnitActiveSec = "1d";
        Persistent = true;
        RandomizedDelaySec = "1h";
        Unit = "clan-destiny-fsflip-reap.service";
      };
    };

    # `nixos-rebuild switch`/`test` runs this synchronously; `fsflip` sees
    # NIXOS_ACTION and creates+mounts without destroying. `dry-activate` runs the
    # separate dry-activation script (hence supportsDryActivation), where `fsflip`
    # forces a dry run. At real boot `fsflip` defers to the unit. Exit 75 is
    # transient and must not fail the rebuild; any other non-zero status is
    # re-raised into the activation script's ERR trap by `(exit "$rc")`.
    system.activationScripts.clan-destiny-fsflip = {
      deps = [ "etc" ];
      supportsDryActivation = true;
      text = ''
        rc=0
        ${fsflip} --dry-run=false || rc=$?
        if [ "$rc" = 75 ]; then
          echo "fsflip: transient condition, deferring to clan-destiny-fsflip.timer" >&2
          rc=0
        fi
        (exit "$rc")
      '';
    };
  };
}
