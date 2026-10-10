# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Helpers shared by the clan services that declare backup jobs through a
# `backups-receiver` role (postgres, etke-cc). This is a plain library, not a
# service; it is exposed as `flake.lib.backups`, which the services reach at
# the service level because they receive `self` through `importApply` at
# registration time.
{ lib }:
let
  # The SSH domain backup hosts live under. Same status as the identical
  # constant in nixosModules/backups.nix: promote to an option only if a
  # second domain ever appears.
  sshDomain = "kalessin.fr";

  # The role every backup-emitting service declares for the machine that
  # receives its jobs. One machine per instance: a job entry has exactly one
  # `remoteHost`, so a second backup destination is a second instance.
  receiverRoleName = "backups-receiver";

  fqdnOf = machineName: "${machineName}.${sshDomain}";
in
{
  inherit sshDomain fqdnOf receiverRoleName;

  machineNameOf = fqdn: lib.removeSuffix ".${sshDomain}" fqdn;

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

  # Resolve the instance's single receiver machine from the `roles` argument
  # of `perInstance`.
  receiverOf =
    serviceName: instanceName: roles:
    let
      names = lib.attrNames (roles.${receiverRoleName}.machines or { });
    in
    if names == [ ] then
      throw (
        "${serviceName} instance '${instanceName}': no ${receiverRoleName} role "
        + "machine; add roles.${receiverRoleName}.machines.<name> to receive "
        + "the backups."
      )
    else
      rec {
        name = lib.head names;
        fqdn = fqdnOf name;
        settings = roles.${receiverRoleName}.machines.${name}.settings;
      };

  # The `endpoint` option every `backups-receiver` role interface carries.
  endpointOption = lib.mkOption {
    description = ''
      Optional SSH connection host clients dial to reach this machine (e.g. a
      `clan-destiny.net` name for a direct route); when null, ssh dials the
      machine's `<name>.${sshDomain}` fqdn, which stays the authorization
      identity either way.
    '';
    type = with lib.types; nullOr nonEmptyStr;
    default = null;
  };
}
