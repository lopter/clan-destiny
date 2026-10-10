# The clan definition: machine list, service module registrations, and the
# inventory (service instances and machine tags). Imported from flake.nix as
# a flake-parts module.
# https://docs.clan.lol/getting-started/flake-parts/
{
  self,
  inputs,
  lib,
  ...
}:
let
  inherit (inputs) destiny-config;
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
          straylight.settings.overrides.wks-sfo-wintermute.systems = [ "x86_64-linux" ];
        };
      };

      remote-builders-trifle-nebula = {
        module = {
          name = "remote-builder";
          input = "self";
        };
        roles.server.machines.trifle-nebula.settings = {
          # x86_64-linux native; aarch64-linux via binfmt
          # (boot.binfmt.emulatedSystems).
          systems = [
            "x86_64-linux"
            "aarch64-linux"
          ];
          supportedFeatures = [
            "nixos-test"
            "benchmark"
            "big-parallel"
            "kvm"
          ];
          maxJobs = 32;
        };
        roles.client.machines.straylight-darwin = { };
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
          "trifle-nebula"
          "lady-3jane"
          "nsrv-sfo-ashpool"
          "nsrv-sfo-jaguar"
          "nsrv-sfo-quark"
          "nsrv-cdg-jellicent"
          "nsrv-cfr-scylla"
          "rpi-cdg-hass"
          "nsrv-cfr2-mulogo"
          "straylight"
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
