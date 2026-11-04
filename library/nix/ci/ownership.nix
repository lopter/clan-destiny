# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The fleet-wide machine ownership table and the values derived from it,
# exposed as `flake.lib.ci.ownership`.
#
# The rows are the role settings of the `clan-destiny/ownership` clan service,
# read through `flake.lib.inventory`. `nixosModules/ci/ownership-assertions.nix`
# reports `diagnostics` as assertions and warnings.
#
# The main values:
#
# - `policiesOf <machine>`: the signing policies that the machine activates;
# - `buildableMachines`: the machines on a system in `buildableSystems`;
# - `deployableMachines`, `isDeployable <machine>`: the buildable machines
#   that have a zone cache. Only these run the deploy agent and get signatures;
# - `signedPolicies`: the policies that reach a deployable machine;
# - `byPolicy`: signed policy -> { refRule, machines };
# - `zoneOf`, `receiverOf <machine>`, `zoneMachinesOf <receiver>`: the zones
#   and their cache hosts;
# - `buildCacheOf <zone>`: the DNS name of the zone cache of a zone;
# - `keyVersionsOf <policy>`: the versions of the key of a policy;
# - `liveKeysOf`, `integrityKeysOf`, `acceptedKeysOf`,
#   `integrityTrustedPublicKeys`: the public halves of the policy keys;
# - `diagnostics`: the lists that the NixOS module asserts and warns on.
{
  lib,
  inputs,
  self,
}:
let
  inherit (inputs.destiny-core.lib) zoneFromHostname;
  inherit (inputs.destiny-config.lib) tailnetDomain;
  inventoryLib = self.lib.inventory;
  generators = self.lib.ci.generators;
  clanLib = inputs.clan-core.clanLib;

  # ---------------------------------------------------------------- the table

  ownershipRoles = inventoryLib.oneInstanceOf { moduleName = "ownership"; };

  byMachine = inventoryLib.settingsByMachine {
    roles = ownershipRoles;
    roleName = "machine";
  };

  machineNames = lib.attrNames byMachine;

  ownerOf = machine: byMachine.${machine}.owner;
  systemOf = machine: byMachine.${machine}.system;

  # True for a machine that has a row and no owner. False for a name with no
  # row.
  isAdminClass = machine: byMachine ? ${machine} && byMachine.${machine}.owner == null;

  # ------------------------------------------------------------ fleet policy

  # The branch of the `admin` signing policy. The clan vars are generated on
  # this branch.
  adminBranch = "wip";

  # The host that evaluates and builds.
  buildHost = "wks-sfo-wintermute";

  # The system doubles that this clan builds. The build host can also emulate
  # `aarch64-linux`, but that is too slow to use.
  # `diagnostics.unproducibleSystems` makes sure that the build host declares
  # each of these systems.
  buildableSystems = [ "x86_64-linux" ];

  # The machines that are not built, written here to record the decision.
  # `diagnostics.unacknowledgedMachines` warns about a machine that is not
  # built and not in this list.
  unbuiltMachines = [
    "rpi-cdg-hass"
    "straylight"
    "straylight-darwin"
  ];

  # The cache host of each zone. The closure of a machine goes to the cache
  # host of its zone, and the machines of the zone substitute from it. No host
  # in `cfr` or `cfr2` has a cache.
  zoneReceivers = {
    cdg = "nsrv-cdg-jellicent";
    cfr = "nsrv-cdg-jellicent";
    cfr2 = "nsrv-cdg-jellicent";
    sfo = "nsrv-sfo-ashpool";
  };

  # The zone of a machine whose name has no zone in it. This has priority over
  # the name.
  zoneByMachine = {
    lady-3jane = "sfo";
    watson = "sfo";
  };

  # The git URL of clan-destiny. The signer and the buildbot master compare it
  # as a string.
  #
  # Keep the URL form. The signer also uses this value as a flake reference,
  # and a flake reference reads the scp-like `user@host:path` as a local path.
  repository = "git+ssh://gitolite@gitolite.kalessin.fr/clan-destiny";

  # The versions of the key of each signing policy, oldest first. A policy
  # that is not here has `defaultKeyVersions`.
  #
  # - `live`: signs, and binds the policy on the machines that accept it;
  # - `retired`: does not sign, but a closure that it signed still verifies;
  # - `revoked`: trusted for nothing.
  #
  # Do not generate a version again in place: a new key is a new version.
  # Nothing sorts this list, so the signer and the targets read the versions in
  # the same order.
  defaultKeyVersions = [
    {
      version = 1;
      state = "live";
    }
  ];
  policyKeyVersions = { };

  keyStates = [
    "live"
    "retired"
    "revoked"
  ];

  # ----------------------------------------------------------------- policies

  # `admin` is the shared policy. `user-<login>` is the policy of a person.
  adminPolicy = "admin";
  userPolicyPrefix = "user-";
  isUserPolicy = policy: lib.hasPrefix userPolicyPrefix policy;
  ownerOfPolicy = policy: lib.removePrefix userPolicyPrefix policy;

  isBuildable = machine: lib.elem (systemOf machine) buildableSystems;
  buildableMachines = lib.filter isBuildable machineNames;

  policiesOf =
    machine:
    let
      row = byMachine.${machine};
    in
    if row.acceptedSigningPolicies != null then
      row.acceptedSigningPolicies
    else if row.owner == null then
      [ adminPolicy ]
    else
      [
        (userPolicyPrefix + row.owner)
        adminPolicy
      ];

  allPolicies = lib.unique (lib.concatMap policiesOf machineNames);

  # The references of a policy, as a structure and not as a regular
  # expression. An anchor check on a regular expression does not stop an
  # alternation, and a structure lets the reader prove that two rules are
  # disjoint.
  refRuleOf =
    policy:
    if policy == adminPolicy then
      {
        kind = "literal";
        ref = "refs/heads/${adminBranch}";
      }
    else
      {
        kind = "ownerPrefix";
        prefix = "refs/heads/${ownerOfPolicy policy}";
      };

  # ------------------------------------------------------------------- zones

  # Keep the parentheses. Without them, `or` takes `zoneFromHostname` as its
  # default and applies the result to `machine`.
  zoneOf = machine: zoneByMachine.${machine} or (zoneFromHostname machine);

  receiverOfZone = zone: zoneReceivers.${zone} or null;

  receiverOf =
    machine:
    let
      zone = zoneOf machine;
    in
    if zone == null then null else receiverOfZone zone;

  # The name of the zone cache of a zone. The name carries the zone of the
  # receiver, so the zones without a receiver of their own use the name of the
  # zone that serves them. The zone cache listens on the tailnet addresses
  # of the receiver only.
  buildCacheOf =
    zone:
    let
      receiver = receiverOfZone zone;
    in
    if receiver == null then
      throw (
        "clan-destiny.ci.ownership: the zone ${toString zone} has no receiver in "
        + "`zoneReceivers`, so it has no zone cache to name."
      )
    else
      "build-cache-${zoneOf receiver}.${tailnetDomain}";

  # A buildable machine with no receiver is an assertion. It is also kept out
  # of this list, so that the default of the deploy agent `enable` does not
  # throw before the assertion reports it.
  deployableMachines = lib.filter (machine: receiverOf machine != null) buildableMachines;
  isDeployable = machine: lib.elem machine deployableMachines;

  zoneMachinesOf = receiver: lib.filter (machine: receiverOf machine == receiver) deployableMachines;

  # Only the buildable machines are read, so that `zoneFromHostname` does not
  # warn about the name of a machine that is not built.
  zones = lib.unique (lib.filter (zone: zone != null) (map zoneOf buildableMachines));

  receivers = lib.unique (lib.filter (receiver: receiver != null) (map receiverOf buildableMachines));

  owners = lib.unique (lib.filter (owner: owner != null) (map ownerOf machineNames));

  # ---------------------------------------------------------- the sign scope

  # The deployable machines that accept a policy.
  machinesOfPolicy =
    policy: lib.filter (machine: lib.elem policy (policiesOf machine)) deployableMachines;

  # A policy that reaches no deployable machine gets no key and no row.
  signedPolicies = lib.filter (policy: machinesOfPolicy policy != [ ]) allPolicies;

  byPolicy = lib.genAttrs signedPolicies (policy: {
    refRule = refRuleOf policy;
    machines = machinesOfPolicy policy;
  });

  # --------------------------------------------------------------------- keys

  keyVersionsOf = policy: policyKeyVersions.${policy} or defaultKeyVersions;

  versionsIn =
    states: policy:
    map (entry: entry.version) (lib.filter (entry: lib.elem entry.state states) (keyVersionsOf policy));

  liveVersionsOf = versionsIn [ "live" ];
  integrityVersionsOf = versionsIn [
    "live"
    "retired"
  ];

  # A signature carries the key name, so the version is part of the name.
  keyNameOf = policy: version: "clan-${policy}-${toString version}";

  # The public half of a policy key. A public shared var is in the repository
  # in clear text, so every machine can read it, also when it does not declare
  # the generator. `clanLib.getPublicValue` knows the file layout of the vars.
  #
  # The trailing newline is removed because a newline in `trusted-public-keys`
  # makes every verification fail, and the error does not tell why.
  publicKeyOf =
    policy: version:
    lib.removeSuffix "\n" (
      clanLib.getPublicValue {
        flake = self;
        generator = generators.signingPolicyKey policy version;
        file = "public-key";
        default = throw (
          "clan-destiny.ci.ownership: the public half of ${keyNameOf policy version} "
          + "has not been generated, so no machine can be told to accept it. Run "
          + "`clan vars generate` on the branch that holds the vars, then commit "
          + "the result: an untracked file is not in the flake and reads exactly "
          + "like a missing one."
        );
      }
    );

  # A public key as `full` (`<key name>:<base64 body>`, the spelling of
  # `trusted-public-keys`), and as its two halves.
  keyEntryOf =
    policy: version:
    let
      full = publicKeyOf policy version;
      parts = lib.splitString ":" full;
    in
    {
      inherit full policy version;
      name = lib.elemAt parts 0;
      key = lib.elemAt parts 1;
    };

  # The keys that bind a policy.
  liveKeysOf = policy: map (keyEntryOf policy) (liveVersionsOf policy);

  # The keys that only show that a path is intact: the live and the retired
  # versions. They never bind a policy.
  integrityKeysOf = policy: map (keyEntryOf policy) (integrityVersionsOf policy);

  acceptedKeysOf = machine: lib.concatMap liveKeysOf (policiesOf machine);

  # Every deployable machine trusts these keys, the receivers too. A closure
  # contains paths that other policies signed, and a cache host checks the
  # signatures of a closure that is copied to it.
  integrityTrustedPublicKeys = map (entry: entry.full) (lib.concatMap integrityKeysOf signedPolicies);

  # -------------------------------------------------------------- diagnostics

  # The systems that the build host declares on the `server` role of each
  # `remote-builder` instance. Only the cross-check below reads it.
  builderSystems =
    let
      instances = lib.attrValues (inventoryLib.instancesOf { moduleName = "remote-builder"; });
      systemsIn =
        roles:
        lib.optionals
          (lib.elem buildHost (
            inventoryLib.machinesOf {
              inherit roles;
              roleName = "server";
            }
          ))
          (inventoryLib.settingsOf {
            inherit roles;
            roleName = "server";
            machineName = buildHost;
          }).systems;
    in
    lib.unique (lib.concatMap systemsIn instances);

  inventoryMachines = lib.attrNames self.clan.inventory.machines;

  # The policies whose key versions repeat a version or use an unknown state.
  malformedKeyVersions = lib.filter (
    policy:
    let
      entries = policyKeyVersions.${policy};
      versions = map (entry: entry.version) entries;
    in
    lib.length (lib.unique versions) != lib.length versions
    || lib.any (entry: !(lib.elem entry.state keyStates)) entries
  ) (lib.attrNames policyKeyVersions);

  diagnostics = {
    # Only the buildable machines need a receiver.
    machinesWithNoReceiver = lib.filter (machine: receiverOf machine == null) buildableMachines;
    machinesWithNoSystem = lib.filter (machine: systemOf machine == null) machineNames;
    emptyPolicies = lib.subtractLists signedPolicies allPolicies;
    unacknowledgedMachines = lib.filter (
      machine: !(isBuildable machine) && !(lib.elem machine unbuiltMachines)
    ) machineNames;
    unknownMachines = lib.filter (machine: !(lib.elem machine inventoryMachines)) machineNames;
    unproducibleSystems = lib.subtractLists builderSystems buildableSystems;
    inherit malformedKeyVersions;
    policiesWithNoLiveKey = lib.filter (policy: liveVersionsOf policy == [ ]) signedPolicies;
    unknownKeyPolicies = lib.subtractLists allPolicies (lib.attrNames policyKeyVersions);
    inherit builderSystems buildHost inventoryMachines;
  };
in
{
  inherit
    acceptedKeysOf
    adminBranch
    adminPolicy
    buildCacheOf
    buildHost
    buildableMachines
    buildableSystems
    byMachine
    byPolicy
    deployableMachines
    diagnostics
    integrityKeysOf
    integrityTrustedPublicKeys
    integrityVersionsOf
    isAdminClass
    isBuildable
    isDeployable
    isUserPolicy
    keyNameOf
    keyVersionsOf
    liveKeysOf
    liveVersionsOf
    machinesOfPolicy
    ownerOf
    ownerOfPolicy
    owners
    policiesOf
    publicKeyOf
    receiverOf
    receiverOfZone
    receivers
    repository
    signedPolicies
    systemOf
    unbuiltMachines
    zoneMachinesOf
    zoneOf
    zones
    ;

  machines = machineNames;
  policies = allPolicies;
  isReceiver = host: lib.elem host receivers;
}
