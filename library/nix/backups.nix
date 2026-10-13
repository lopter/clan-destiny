# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The inventory-derived part of the fleet-wide backup job table, plus the
# helpers the backup-emitting clan services share. Exposed as
# `flake.lib.backups`.
#
# `jobsByName` is computed ONCE here, at the flake level, and
# `nixosModules/backups.nix` defines it as `clan-destiny.backups.jobsByName` on
# every NixOS machine. Every host therefore lists every job. Two properties
# follow from computing it once:
#
# 1. The two ends of a job cannot disagree. A per-machine computation reads the
#    rendering machine's own NixOS config, so the receiver's copy of a job
#    carried the receiver's values for the sender's fields.
# 2. A row holds no store path and no per-machine secret path, so a host's
#    `/etc/clan-destiny-backups.json` does not depend on the packages of the
#    workloads it does not run.
#
# Each row holds only values that read the same on every host: an fqdn built
# from `destiny-config.lib.domain`, the one definition of the fleet's DNS
# domain, a directory from an inventory role setting, a ZFS dataset name. This function
# has no NixOS `config`, so a value a row needs must come from the inventory or
# from flake-level data; that is why the paths these rows carry are role
# settings and not machine options.
#
# The fields that cannot read the same on every host -- the hook programs --
# are NOT part of a row. The service role that runs the job adds them to its
# own row, in its own machine's evaluation; see
# `clanServices/postgres/default.nix` and `clanServices/etke-cc/default.nix`.
{
  lib,
  inputs,
  self,
}:
let
  inherit (inputs.destiny-config.lib) hostnameToFqdn;
  inherit (inputs.destiny-core.lib) idFromHostname zoneFromHostname;

  # The role every backup-emitting service declares for the machine that
  # receives its jobs. One machine per instance: a job row has exactly one
  # `remoteHost`, so a second backup destination is a second instance.
  receiverRoleName = "backups-receiver";

  # Canonicalize a directory path for rsync so that it ends with exactly one
  # `/` (rsync's "copy the directory's contents" spelling).
  rsyncDir =
    dir:
    let
      matched = builtins.match "(.*[^/])/*" dir;
    in
    if matched == null then
      throw "clan-destiny backups: cannot canonicalize directory path '${dir}' for rsync"
    else
      "${lib.head matched}/";

  # The resolved view of one service instance's roles: tags are expanded to
  # machines and each machine's settings are evaluated against the role
  # interface, so defaults apply and types are checked. clan-core builds the
  # service id as `<input name>-<module name>`
  # (clan-core modules/clan/distributed-services.nix); every service in this
  # file is registered with `input = "self"`.
  #
  # This is the single point that reads `self.clan._services`, which is
  # internal to clan-core. A rename there is a one-line change in this
  # function. The read is safe from inside a machine's own evaluation: the role
  # data comes from `clan.inventory`, which clan-core resolves BEFORE it builds
  # a machine's import list, so a machine module that reads it forces a value
  # that is already computed.
  #
  # The raw `clan.inventory` is the wrong source: role settings there are
  # unevaluated deferred modules (`{ imports = [ … ]; }`) and role `machines`
  # is empty until tags resolve.
  instanceRoles =
    { moduleName, instanceName }:
    let
      serviceId = "self-${moduleName}";
      services = self.clan._services.allServices;
      service =
        services.${serviceId} or (throw (
          "clan-destiny backups: no clan service '${serviceId}'; "
          + "register ${moduleName} in clan.modules with input = \"self\""
        ));
    in
    service.instances.${instanceName}.roles or (throw (
      "clan-destiny backups: clan service '${serviceId}' has no instance "
      + "'${instanceName}'; add inventory.instances.${instanceName}"
    ));

  machinesOf = { roles, roleName }: lib.attrNames (roles.${roleName}.machines or { });

  settingsOf =
    {
      roles,
      roleName,
      machineName,
    }:
    roles.${roleName}.machines.${machineName}.finalSettings.config;

  # The single machine of a role whose service manifest constrains it to one.
  # The constraint is already declared in the manifest; this throw names the
  # instance so a failure during table construction is readable.
  oneMachineOf =
    {
      serviceName,
      instanceName,
      roles,
      roleName,
    }:
    let
      names = machinesOf { inherit roles roleName; };
    in
    if lib.length names == 1 then
      lib.head names
    else
      throw (
        "${serviceName} instance '${instanceName}': role '${roleName}' holds "
        + "${toString (lib.length names)} machines, it must hold exactly one"
      );

  # PostgreSQL: one rsync push per `server` machine to the instance's single
  # receiver, into a per-zone directory. `localPath` is the server's dump
  # directory, which the role setting owns, so it reads the same on every host.
  postgresJobs =
    let
      serviceName = "clan-destiny/postgres";
      instanceName = "postgres";
      roles = instanceRoles {
        moduleName = "postgres";
        inherit instanceName;
      };
      receiverName = oneMachineOf {
        inherit serviceName instanceName roles;
        roleName = receiverRoleName;
      };
      receiver = settingsOf {
        inherit roles;
        roleName = receiverRoleName;
        machineName = receiverName;
      };
      mkJob =
        machineName:
        let
          server = settingsOf {
            inherit roles machineName;
            roleName = "server";
          };
          machineId = idFromHostname machineName;
          receiverId = idFromHostname receiverName;
        in
        lib.nameValuePair "postgres_${machineId}_on_${receiverId}" {
          type = "rsync";
          direction = "push";
          localHost = hostnameToFqdn machineName;
          localPath = rsyncDir server.dumpDir;
          remoteHost = hostnameToFqdn receiverName;
          remoteEndpoint = receiver.endpoint;
          remotePath = rsyncDir "${receiver.baseDir}/${zoneFromHostname machineName}/postgres";
        };
      postgresMachines = machinesOf {
        inherit roles;
        roleName = "server";
      };
    in
    postgresMachines |> (map mkJob) |> builtins.listToAttrs;

  # The etke.cc VM: one rsync push of the disk-image directory from the single
  # `host` machine to the single receiver.
  etkeCcJobs =
    let
      serviceName = "clan-destiny/etke-cc";
      instanceName = "etke-cc";
      roles = instanceRoles {
        moduleName = "etke-cc";
        inherit instanceName;
      };
      vmHostName = oneMachineOf {
        inherit serviceName instanceName roles;
        roleName = "host";
      };
      vmHost = settingsOf {
        inherit roles;
        roleName = "host";
        machineName = vmHostName;
      };
      receiverName = oneMachineOf {
        inherit serviceName instanceName roles;
        roleName = receiverRoleName;
      };
      receiver = settingsOf {
        inherit roles;
        roleName = receiverRoleName;
        machineName = receiverName;
      };
    in
    {
      qemu_etke_cc = {
        type = "rsync";
        direction = "push";
        localHost = hostnameToFqdn vmHostName;
        # The directory that holds the VM's raw disk image. Deliberately NO
        # trailing slash: the tool keeps the configured slashes, so rsync
        # mirrors the directory itself (not its contents) into `backupDir`,
        # which is the layout that already exists on the receiver.
        localPath = dirOf vmHost.diskImage;
        remoteHost = hostnameToFqdn receiverName;
        remoteEndpoint = receiver.endpoint;
        remotePath = rsyncDir receiver.backupDir;
      };
    };
in
{
  inherit
    receiverRoleName
    rsyncDir
    ;

  # The inventory-derived rows. The static rows come from a destiny-config
  # NixOS module, which every machine imports; both sets merge into
  # `clan-destiny.backups.jobsByName`.
  jobsByName = postgresJobs // etkeCcJobs;

  # The `endpoint` option every `backups-receiver` role interface carries.
  endpointOption = lib.mkOption {
    description = ''
      Optional SSH connection host clients dial to reach this machine (e.g. a
      `clan-destiny.net` name for a direct route); when null, ssh dials the
      machine's fqdn, which stays the authorization identity either way.
    '';
    type = with lib.types; nullOr nonEmptyStr;
    default = null;
  };
}
