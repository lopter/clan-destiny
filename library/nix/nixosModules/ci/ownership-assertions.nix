# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The assertions and warnings of the fleet-wide ownership table,
# `self.lib.ci.ownership`.
#
# This module declares no option. An assertion names the machine and stops
# its build, but a `throw` in the flake-level table names no machine. Thus the
# table reports its faults here. Each machine reports the fleet-wide faults.
{
  config,
  lib,
  self,
  ...
}:
let
  ownership = self.lib.ci.ownership;
  inherit (ownership) diagnostics;
  inherit (config.networking) hostName;
in
{
  assertions = [
    {
      assertion = diagnostics.unknownMachines == [ ];
      message = ''
        clan-destiny.ci.ownership: these rows name no machine of this clan:
        ${lib.concatStringsSep ", " diagnostics.unknownMachines}.
        Every row must name a machine in clan.inventory.machines:
        ${lib.concatStringsSep ", " diagnostics.inventoryMachines}.
        Look for a decommissioned host in the ownership instance.
      '';
    }
    {
      assertion = lib.elem hostName ownership.machines;
      message = ''
        clan-destiny.ci.ownership: ${hostName} has no ownership row, so this
        machine has no owner, no accepted signing policy and no receiver, and
        nothing would ever be deployed to it. Add it to the machines of the
        `ownership` instance in library/nix/clan/flake-module.nix.
      '';
    }
    {
      assertion = diagnostics.machinesWithNoReceiver == [ ];
      message = ''
        clan-destiny.ci.ownership: these machines resolve to no cache host:
        ${lib.concatStringsSep ", " diagnostics.machinesWithNoReceiver}.
        A closure built for them would be signed and copied nowhere. Add the
        missing zone to `zoneReceivers`, or name the zone of the machine in
        `zoneByMachine` when its name does not carry one, both in
        library/nix/ci/ownership.nix. Only the machines this clan builds are
        checked.
      '';
    }
    {
      assertion = diagnostics.machinesWithNoSystem == [ ];
      message = ''
        clan-destiny.ci.ownership: these machines declare no nix system double:
        ${lib.concatStringsSep ", " diagnostics.machinesWithNoSystem}.
        Set `system` in the settings of each machine in the ownership
        instance.
      '';
    }
    {
      assertion = diagnostics.unproducibleSystems == [ ];
      message = ''
        clan-destiny.ci.ownership: `buildableSystems` names systems the builder
        does not produce:
        ${lib.concatStringsSep ", " diagnostics.unproducibleSystems}.
        The build host, ${diagnostics.buildHost}, produces
        ${lib.concatStringsSep ", " diagnostics.builderSystems}, as its rows on
        the `remote-builder` server role declare. Drop the system from
        `buildableSystems` in library/nix/ci/ownership.nix, or add it to the
        `systems` of that role.
      '';
    }
    {
      assertion = diagnostics.malformedKeyVersions == [ ];
      message = ''
        clan-destiny.ci.ownership: the key versions of these signing policies
        are malformed: ${lib.concatStringsSep ", " diagnostics.malformedKeyVersions}.
        Write each version once, with a state of `live`, `retired` or
        `revoked`, in `policyKeyVersions` in library/nix/ci/ownership.nix. A
        new key is a new version.
      '';
    }
    {
      assertion = diagnostics.policiesWithNoLiveKey == [ ];
      message = ''
        clan-destiny.ci.ownership: these signing policies reach a machine but
        have no live key: ${lib.concatStringsSep ", " diagnostics.policiesWithNoLiveKey}.
        Nothing can be signed or deployed under them. Add the next version as
        `live` in `policyKeyVersions` in library/nix/ci/ownership.nix, then run
        `clan vars generate`.
      '';
    }
  ];

  warnings =
    lib.optional (diagnostics.unacknowledgedMachines != [ ]) ''
      clan-destiny.ci.ownership: these machines get no builders, because their
      nix system double is not in `buildableSystems`
      (${lib.concatStringsSep ", " ownership.buildableSystems}):
      ${lib.concatStringsSep ", " diagnostics.unacknowledgedMachines}.
      Add their system to `buildableSystems` to build them, or name them in
      `unbuiltMachines` to record that this clan does not build them, both in
      library/nix/ci/ownership.nix.
    ''
    ++ lib.optional (diagnostics.emptyPolicies != [ ]) ''
      clan-destiny.ci.ownership: these signing policies reach no machine that
      is deployed to: ${lib.concatStringsSep ", " diagnostics.emptyPolicies}.
      No keypair is generated for them, and nothing can be signed under them.
      This follows from `buildableSystems`.
    ''
    ++ lib.optional (diagnostics.unknownKeyPolicies != [ ]) ''
      clan-destiny.ci.ownership: `policyKeyVersions` names policies no machine
      accepts: ${lib.concatStringsSep ", " diagnostics.unknownKeyPolicies}.
      Nothing reads these entries. Remove them, or check the spelling against
      the policies of the ownership instance.
    '';
}
