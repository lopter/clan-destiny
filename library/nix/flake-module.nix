# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  self,
  inputs,
  lib,
  ...
}:
{
  # The fleet-wide backup job table and the helpers the backup-emitting clan
  # services share. It takes `self` because it reads the resolved inventory,
  # and `inputs` because it reads the domain constant and the hostname helpers.
  flake.lib.backups = import ./backups.nix { inherit lib inputs self; };
  # The resolved view of the clan inventory. It is the only reader of
  # `self.clan._services`.
  flake.lib.inventory = import ./inventory.nix { inherit lib self; };
  # The generator names and the ownership table of the continuous integration
  # modules. Define it here: flake-parts accepts only one definition of
  # `flake.lib`.
  flake.lib.ci = import ./ci { inherit lib inputs self; };
  flake.lib.mkSyncthingInitIgnoreService = (import ./mkSyncthingInitIgnoreService.nix) lib;
  # Generate a locally-administered unicast MAC address deterministically from
  # a hostname and the name of the host interface the virtual interface is
  # attached to. Uses the first 5 octets of a SHA-256 hash, prefixed with 02:
  # (locally-administered, unicast).
  flake.lib.mkLocalVirtualMac =
    { hostname, ifname }:
    let
      hash = builtins.hashString "sha256" "${hostname}/${ifname}";
      octets = map (i: builtins.substring (i * 2) 2 hash) [ 0 1 2 3 4 ];
    in
      "02:" + lib.concatStringsSep ":" octets;
  # Get the partition of the given number for the given storage device. Expand
  # to the correct path whether devices are addressed using /dev/disk/by- or
  # using something of the like of /dev/sda:
  flake.lib.diskPart =
    number: diskName:
    if builtins.isList (builtins.match ".+by-(id|uuid).+" diskName) then
      "${diskName}-part${toString number}"
    else
      "${diskName}${toString number}";
  flake.lib.diskById = id: "/dev/disk/by-id/${id}";
  flake.lib.mkZpool = hostId: params:
    assert lib.assertMsg
      (builtins.match "[0-9a-fA-F]{8}" hostId != null)
      "mkZpool: hostId must be 8 hexadecimal characters (networking.hostId), got ${hostId}";
    params // {
      type = "zpool";
      preCreateHook = ''
        # Set our hostId so that we don't inherit the one from the installer
        # environment, otherwise the pool won't import once we reboot after
        # the install:
        if [ -L /etc/hostid ]; then
          # Move the file from the installer out of the way so that we don't
          # try to write directly into the read-only nix store.
          mv /etc/hostid /etc/hostid.orig
        fi
        zgenhostid -f ${lib.escapeShellArg hostId}
      '';
    };
}
