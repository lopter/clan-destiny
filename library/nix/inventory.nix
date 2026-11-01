# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The resolved view of the clan inventory, exposed as `flake.lib.inventory`.
#
# This file is the only reader of `self.clan._services`, which is internal to
# clan-core. If clan-core renames it, change `serviceOf` only.
#
# Do not read the raw `clan.inventory` instead. Its role settings are
# unevaluated deferred modules, and its role `machines` stay empty until the
# tags resolve.
#
# A machine module can read this view safely. clan-core resolves
# `clan.inventory` before it builds the import list of a machine.
{
  lib,
  self,
}:
let
  # clan-core names a service `<input name>-<module name>`. Every service of
  # this repository uses `input = "self"`.
  serviceOf =
    moduleName:
    let
      serviceId = "self-${moduleName}";
      services = self.clan._services.allServices;
    in
    services.${serviceId} or (throw (
      "clan-destiny inventory: no clan service '${serviceId}'; "
      + "register ${moduleName} in clan.modules with input = \"self\""
    ));

  # The roles of the instance `instanceName` of the service `moduleName`.
  instanceRoles =
    { moduleName, instanceName }:
    (serviceOf moduleName).instances.${instanceName}.roles or (throw (
      "clan-destiny inventory: clan service 'self-${moduleName}' has no instance "
      + "'${instanceName}'; add inventory.instances.${instanceName}"
    ));

  # The roles of each instance of a service, keyed by instance name.
  instancesOf =
    { moduleName }: lib.mapAttrs (_: instance: instance.roles or { }) (serviceOf moduleName).instances;

  # The roles of the only instance of a service. Throws when the service has
  # no instance or more than one.
  oneInstanceOf =
    { moduleName }:
    let
      instances = instancesOf { inherit moduleName; };
      names = lib.attrNames instances;
    in
    if lib.length names == 1 then
      instances.${lib.head names}
    else
      throw (
        "clan-destiny inventory: clan service 'self-${moduleName}' has "
        + "${toString (lib.length names)} instances (${lib.concatStringsSep ", " names}); "
        + "it must have exactly one"
      );

  # The names of the machines of a role.
  machinesOf = { roles, roleName }: lib.attrNames (roles.${roleName}.machines or { });

  # The settings of a machine in a role, evaluated against the role interface.
  # `finalSettings.config` has the defaults and the type checks applied.
  settingsOf =
    {
      roles,
      roleName,
      machineName,
    }:
    roles.${roleName}.machines.${machineName}.finalSettings.config;

  # The settings of each machine of a role, keyed by machine name.
  settingsByMachine =
    { roles, roleName }:
    lib.genAttrs (machinesOf { inherit roles roleName; }) (
      machineName: settingsOf { inherit roles roleName machineName; }
    );

  # The single machine of a role. Throws, with the instance name, when the
  # role does not hold exactly one machine.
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
in
{
  inherit
    instanceRoles
    instancesOf
    machinesOf
    oneInstanceOf
    oneMachineOf
    settingsByMachine
    settingsOf
    ;
}
