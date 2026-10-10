# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The etke.cc QEMU VM and its backup: the single `host` role machine runs the
# VM (`clan-destiny.etke-cc`) and pushes its disk-image directory to the
# single `backups-receiver` machine.
#
# The host role emits the job with the QMP snapshot hooks built in its own
# machine eval (they are store paths and reference the host's
# `clan-destiny.etke-cc` options); the receiver emits the same job without
# hooks, which is sound because sshd-agent never reads hook fields. All other
# fields are computed from the same static inputs on both ends —
# `etke-cc.diskImage` defaults fleet-wide, so `localPath` serializes
# identically too.
{ self }:
{ lib, ... }:
let
  backupsLib = self.lib.backups;
  serviceName = "clan-destiny/etke-cc";
  jobName = "qemu_etke_cc";

  # Evaluated in a participating machine's own NixOS eval; `config` is that
  # machine's config. `hooks` is only passed by the host role.
  mkInstanceJobs =
    {
      instanceName,
      roles,
      config,
      hooks ? { },
    }:
    let
      receiver = backupsLib.receiverOf serviceName instanceName roles;
      hostNames = lib.attrNames (roles.host.machines or { });
      hostName =
        if hostNames == [ ] then
          throw (
            "${serviceName} instance '${instanceName}': no host role machine; "
            + "add roles.host.machines.<name> to run the VM."
          )
        else
          lib.head hostNames;
    in
    {
      ${jobName} = {
        type = "rsync";
        direction = "push";
        localHost = backupsLib.fqdnOf hostName;
        # The directory holding the VM's raw disk image. Deliberately NO
        # trailing slash: the tool preserves the configured slashes, so rsync
        # mirrors the directory itself (not its contents) into `backupDir`,
        # which is the pre-existing layout on the receiver.
        localPath = dirOf config.clan-destiny.etke-cc.diskImage;
        remoteHost = receiver.fqdn;
        remoteEndpoint = receiver.settings.endpoint;
        remotePath = backupsLib.rsyncDir receiver.settings.backupDir;
      }
      // hooks;
    };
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
    perInstance =
      { instanceName, roles, ... }:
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
            # qemu-backup-hooks is generic; the etke.cc specifics come from
            # this host's `clan-destiny.etke-cc` options. One wrapper per hook
            # slot since hook fields take a bare program path; the group-level
            # flags precede the subcommand.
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

            clan-destiny.backups.jobsByName = mkInstanceJobs {
              inherit instanceName roles config;
              hooks = {
                preDumpCommand = qemuHook "pre-dump";
                postDumpCommand = qemuHook "post-dump";
                preRestoreCommand = qemuHook "pre-restore";
                postRestoreCommand = qemuHook "post-restore";
              };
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

    perInstance =
      { instanceName, roles, ... }:
      {
        nixosModule =
          { config, ... }:
          {
            clan-destiny.backups.jobsByName = mkInstanceJobs {
              inherit instanceName roles config;
            };
          };
      };
  };
}
