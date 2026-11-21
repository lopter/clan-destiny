# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The clan definition: machine list, service module registrations, and the
# inventory (service instances and machine tags). Imported from flake.nix as
# a flake-parts module.
{
  self,
  inputs,
  lib,
  ...
}:
let
  inherit (inputs) destiny-config;

  systemByMachine = {
    lady-3jane = "x86_64-linux";
    nsrv-cdg-jellicent = "x86_64-linux";
    nsrv-cfr-scylla = "x86_64-linux";
    nsrv-sfo-ashpool = "x86_64-linux";
    nsrv-sfo-jaguar = "x86_64-linux";
    nsrv-sfo-quark = "x86_64-linux";
    rpi-cdg-hass = "aarch64-linux";
    straylight = "aarch64-linux";
    straylight-darwin = "aarch64-darwin";
    watson = "x86_64-linux";
    wks-sfo-wintermute = "x86_64-linux";
  };

  ownerByMachine =
    destiny-config.lib.usergroups.familyUsers
    |> lib.mapAttrsToList (
      userName: userCfg: map (machine: { ${machine} = [ userName ]; }) userCfg.ownedMachines
    )
    |> lib.flatten
    |> lib.zipAttrsWith (_machine: lib.concatLists)
    |> lib.mapAttrs (
      machine: owners:
      assert lib.assertMsg (systemByMachine ? ${machine}) ''
        destiny-config usergroups: the users ${toString owners} own the machine
        ${machine}, which is not in `systemByMachine` in
        library/nix/clan/flake-module.nix. Fix the `ownedMachines` of these
        users, or add the machine to the clan.
      '';
      assert lib.assertMsg (lib.length owners == 1) ''
        destiny-config usergroups: the machine ${machine} has more than one
        owner: ${toString owners}. Remove it from the `ownedMachines` of all
        users but one.
      '';
      lib.head owners
    );
in
{
  clan = {
    inherit self;

    meta.name = "ClanDestiny";

    # Make flake available in modules
    specialArgs = { inherit self; };

    modules = {
      # The backup-emitting services take `self` up front (importApply) so the
      # flake — notably `self.lib.backups` — is available at the service
      # level, not just inside the deferred machine modules.
      etke-cc = lib.modules.importApply ../clanServices/etke-cc/default.nix { inherit self; };
      ownership = ../clanServices/ownership/default.nix;
      postgres = lib.modules.importApply ../clanServices/postgres/default.nix { inherit self; };
      remote-builder = ../clanServices/remote-builder/default.nix;
    };

    inventory.machines = {
      straylight-darwin.machineClass = "darwin";
      nsrv-cdg-jellicent.tags = [ "postgres" ];
      nsrv-sfo-ashpool.tags = [ "postgres" ];
    };

    inventory.instances = {
      sshd = {
        module = {
          name = "sshd";
          input = "clan-core";
        };
        roles.server.tags = [ "all" ];
        roles.client.tags = [ "all" ];
      };

      user-root = {
        module = {
          name = "users";
          input = "clan-core";
        };
        roles.default.tags = [ "all" ];
        roles.default.settings = {
          user = "root";
          prompt = false;
        };
      };

      # One row for each machine of the clan.
      ownership = {
        module = {
          name = "ownership";
          input = "self";
        };
        roles.machine.machines = lib.flip lib.mapAttrs systemByMachine (machine: system: {
          settings = {
            inherit system;
            owner = ownerByMachine.${machine} or null;
          };
        });
      };

      remote-builders-wintermute = {
        module = {
          name = "remote-builder";
          input = "self";
        };
        roles.server.machines.wks-sfo-wintermute.settings = {
          # aarch64-linux via binfmt (boot.binfmt.emulatedSystems).
          systems = [
            "x86_64-linux"
            "aarch64-linux"
          ];
          supportedFeatures = [
            "benchmark"
            "big-parallel"
            "kvm"
            "nixos-test"
            "uid-range"
          ];
          maxJobs = 32;
        };
        roles.client.machines = {
          lady-3jane = { };
          # Both straylight hosts build aarch64-linux themselves, so neither
          # needs wintermute's binfmt emulation of it:
          straylight.settings.overrides.wks-sfo-wintermute.systems = [ "x86_64-linux" ];
          straylight-darwin.settings.overrides.wks-sfo-wintermute.systems = [ "x86_64-linux" ];
        };
      };

      postgres = {
        module = {
          name = "postgres";
          input = "self";
        };
        roles.server.tags = [ "postgres" ];
        roles.backups-receiver.machines.nsrv-cfr-scylla.settings = {
          endpoint = "nsrv-cfr-scylla.v6.clan-destiny.net";
          baseDir = "/stash/goinfre/backups/by-zone";
          pool = "zpool-goinfre";
        };
      };

      etke-cc = {
        module = {
          name = "etke-cc";
          input = "self";
        };
        roles.host.machines.nsrv-cdg-jellicent = { };
        roles.backups-receiver.machines.nsrv-sfo-ashpool.settings = {
          # The direct public-IPv6 name, which does not route over Tailscale;
          # ssh verifies its host key via ssh_known_hosts (the v6 names are in
          # knownHosts.nix).
          endpoint = "nsrv-sfo-ashpool.v6.clan-destiny.net";
          backupDir = "/stash/volumes/backups/qemu-etke-cc";
        };
      };
    };

    machines =
      let
        names = [
          "lady-3jane"
          "nsrv-sfo-ashpool"
          "nsrv-sfo-jaguar"
          "nsrv-sfo-quark"
          "nsrv-cdg-jellicent"
          "nsrv-cfr-scylla"
          "rpi-cdg-hass"
          "straylight"
          "watson"
          "wks-sfo-wintermute"
        ];
        mkMachine =
          hostname:
          let
            # We need to resolve those imports ahead of module evaluation,
            # because using the config (via `config.networking.hostName`)
            # while modules are being collected for evaluation will cause an
            # infinite recursion:
            hostConfigModules = builtins.filter builtins.pathExists [
              (../../../machines + "/${hostname}/configuration.nix")
              (../../../machines + "/${hostname}/disko.nix")
              (../../../machines + "/${hostname}/hardware-configuration.nix")
              ((builtins.toPath destiny-config) + "/machines/${hostname}/configuration.nix")
            ];
            privateConfigModules = lib.optionals (builtins.hasAttr "nixosModules" destiny-config) (
              builtins.attrValues destiny-config.nixosModules
            );
          in
          {
            imports =
              hostConfigModules
              ++ privateConfigModules
              ++ [
                self.nixosModules.shared
              ];
            networking.hostName = hostname;
          };
      in
      lib.genAttrs names mkMachine
      // {
        straylight-darwin = {
          imports =
            let
              hostConfigModules = builtins.filter builtins.pathExists [
                ../../../machines/straylight-darwin/configuration.nix
                ((builtins.toPath destiny-config) + "/machines/straylight-darwin/configuration.nix")
              ];
              privateConfigModules = lib.optionals (builtins.hasAttr "darwinModules" destiny-config) (
                builtins.attrValues destiny-config.darwinModules
              );
            in
            hostConfigModules ++ privateConfigModules;
          networking.hostName = "straylight-darwin";
        };
      };
  };
}
