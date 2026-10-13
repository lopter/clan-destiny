# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The etke.cc QEMU VM and its backup: the single `host` role machine runs the
# VM (`clan-destiny.etke-cc`) and pushes its disk-image directory to the single
# `backups-receiver` machine.
#
# The service does NOT build the backups job row. `flake.lib.backups.jobsByName`
# builds it once from this instance's resolved roles, and every machine in the
# fleet lists it. This service adds the four fields that a row cannot hold,
# because they are store paths that only resolve on the machine that runs the
# job: the QMP snapshot hooks. The `host` role adds them in its own machine's
# evaluation.
{ self }:
{ ... }:
let
  backupsLib = self.lib.backups;
  serviceName = "clan-destiny/etke-cc";
  # The single job of this service. `flake.lib.backups` builds the row under
  # the same name.
  jobName = "qemu_etke_cc";
in
{
  _class = "clan.service";
  manifest.name = serviceName;
  manifest.description = "The etke.cc QEMU VM and its backup";
  manifest.readme = builtins.readFile ./README.md;
  manifest.categories = [ "System" ];

  manifest.constraints.roles.host.minMachines = 1;
  manifest.constraints.roles.host.maxMachines = 1;
  manifest.constraints.roles.${backupsLib.receiverRoleName}.minMachines = 1;
  manifest.constraints.roles.${backupsLib.receiverRoleName}.maxMachines = 1;

  roles.host = {
    description = ''
      The machine running the etke.cc QEMU VM. Holding the role enables
      `clan-destiny.etke-cc`; its per-machine options without defaults
      (vlanId, macAddress, rootAuthorizedKeys) still come from the machine's
      own configuration.
    '';
    interface =
      { lib, ... }:
      {
        options.diskImage = lib.mkOption {
          description = ''
            Path to the VM's raw disk image. It is a role setting, not a machine
            option, because the job row that carries its parent directory as
            `localPath` is part of the table on every host: a machine option
            only holds the correct value on the machine that runs the VM. The
            role module assigns it to `clan-destiny.etke-cc.diskImage`, so there
            is one source of truth. To give the VM a different image path, set
            `roles.host.machines.<name>.settings.diskImage` in the inventory,
            never the machine's own configuration.
          '';
          type = lib.types.nonEmptyStr;
          default = "/stash/volumes/qemu-etke-cc/disk.raw";
        };
      };

    perInstance =
      { instanceName, settings, ... }:
      {
        nixosModule =
          {
            config,
            lib,
            pkgs,
            ...
          }:
          let
            cfg = config.clan-destiny.etke-cc;
            qemuHooks = self.inputs.destiny-core.packages.${pkgs.stdenv.hostPlatform.system}.qemu-backup-hooks;
            # qemu-backup-hooks is generic; the etke.cc specifics come from this
            # host's `clan-destiny.etke-cc` options. One wrapper per hook slot
            # since hook fields take a bare program path; the group-level flags
            # precede the subcommand.
            qemuHook =
              subcommand:
              pkgs.writeShellScript "etke-cc-${subcommand}" ''
                exec ${qemuHooks}/bin/clan-destiny-qemu-backup-hooks \
                  --qmp-socket ${lib.escapeShellArg cfg.qmpSocket} \
                  --base-image ${lib.escapeShellArg cfg.diskImage} \
                  ${subcommand} "$@"
              '';
          in
          {
            clan-destiny.etke-cc.enable = true;
            clan-destiny.etke-cc.diskImage = settings.diskImage;

            # The hooks below attach to a row that `flake.lib.backups` must have
            # built. If the two names disagree, the hooks would create a row
            # with no `type`, and the module system would report a missing
            # option instead of the real cause.
            assertions = [
              {
                assertion = config.clan-destiny.backups.jobsByName ? ${jobName};
                message = ''
                  clan-destiny/etke-cc: job '${jobName}' is not in the
                  fleet-wide job table; flake.lib.backups.jobsByName must build
                  a row for instance '${instanceName}' under this name.
                '';
              }
            ];

            # Sender-only fields. They are store paths, so only this machine may
            # define them: a row is rendered on every host, and a host must not
            # depend on the packages of a workload it does not run.
            clan-destiny.backups.jobsByName.${jobName} = {
              preDumpCommand = qemuHook "pre-dump";
              postDumpCommand = qemuHook "post-dump";
              preRestoreCommand = qemuHook "pre-restore";
              postRestoreCommand = qemuHook "post-restore";
            };
          };
      };
  };

  roles.${backupsLib.receiverRoleName} = {
    description = ''
      The machine receiving the VM's disk-image directory.
    '';
    interface =
      { lib, ... }:
      {
        options = {
          endpoint = backupsLib.endpointOption;
          backupDir = lib.mkOption {
            description = "Directory the VM's disk-image directory is mirrored into.";
            type = lib.types.nonEmptyStr;
          };
        };
      };

    # The receiver adds no job fields. It holds the inbound row because every
    # host holds every row, and `sshd-agent` reads only the fields that
    # `flake.lib.backups` already built, never a hook field.
    perInstance = { ... }: { };
  };
}
