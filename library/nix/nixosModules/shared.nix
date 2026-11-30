# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  self,
  lib,
  config,
  pkgs,
  ...
}:
let
  inherit (self.inputs)
    destiny-config
    destiny-core
    harmonia
    home-manager
    nix-grpc-store
    ;
  inherit (config.clan-destiny.typed-tags) knownHosts interfacesByRole;

  hostName = config.networking.hostName;
  hostDetails = knownHosts.${hostName};
in
{
  imports = [
    harmonia.nixosModules.harmonia
    home-manager.nixosModules.home-manager
    nix-grpc-store.nixosModules.client
    nix-grpc-store.nixosModules.server

    self.nixosModules.acl-watcher
    self.nixosModules.ai-agents-ssh-ca
    self.nixosModules.andon
    self.nixosModules.anki-sync-server
    self.nixosModules.avahi
    self.nixosModules.backups
    self.nixosModules.base-pkgs
    self.nixosModules.battery-charge-limit
    self.nixosModules.certbot-vault
    self.nixosModules.certbot-vault-agent
    self.nixosModules.ci-buildbot-master
    self.nixosModules.ci-buildbot-worker
    self.nixosModules.ci-clan-evaluator
    self.nixosModules.ci-clan-signer
    self.nixosModules.ci-clan-signer-store
    self.nixosModules.ci-deploy-agent
    self.nixosModules.ci-deploy-keys
    self.nixosModules.ci-git-credential
    self.nixosModules.ci-gitolite-hook
    self.nixosModules.ci-harmonia
    self.nixosModules.ci-ownership-assertions
    self.nixosModules.etke-cc
    self.nixosModules.fsflip
    self.nixosModules.hass-pam-authenticate
    self.nixosModules.lanzaboote
    self.nixosModules.lightsd
    self.nixosModules.load-zfs-keys
    self.nixosModules.linux
    self.nixosModules.monfree
    self.nixosModules.nginx
    self.nixosModules.nginx-nixos-proxy-cache
    self.nixosModules.nix-grpc-store
    self.nixosModules.nix-sandbox-ld
    self.nixosModules.nix-settings
    self.nixosModules.nixpkgs
    self.nixosModules.pam
    self.nixosModules.pihole-ftl
    self.nixosModules.postfix-relay
    self.nixosModules.postgresql
    self.nixosModules.print-server
    self.nixosModules.print-vm
    self.nixosModules.rasdaemon
    self.nixosModules.saned
    self.nixosModules.sleep-inhibitors
    self.nixosModules.smartd
    self.nixosModules.ssh
    self.nixosModules.starrs-gate
    self.nixosModules.syncthing
    self.nixosModules.typed-tags
    self.nixosModules.udm-reconcile
    self.nixosModules.unbound
    self.nixosModules.usergroups
    self.nixosModules.vault
  ];

  config = {
    assertions = [
      {
        assertion =
        let
          usesZFS = builtins.any (e: e.fsType == "zfs") (builtins.attrValues config.fileSystems);
          # The hostId from the installer leaked into jellicent, let's not have that again in the future:
          usesDefaultHostId = config.networking.hostId == "8425e349" && config.networking.hostName != "nsrv-cdg-jellicent";
        in
            !usesZFS || !usesDefaultHostId;
        message = "config.networking.hostId must be set when ZFS is in use";
      }
    ];

    clan.core = {
      # Set this for clan commands use ssh i.e. `clan machines update`
      # If you change the hostname, you need to update this line to root@<new-hostname>
      # This only works however if you have avahi running on your admin machine else use IP
      networking.targetHost = "root@${hostDetails.endPoint}";
      networking.forwardAgent = true;
      settings.state-version.enable = true;
    };

    # Build user profiles with the system build rather than at activation
    # time, so that activation does not fail when `max-jobs` is 0.
    home-manager.useUserPackages = true;                                    

    networking.networkmanager.wifi.backend = lib.mkDefault "iwd";

    nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");

    i18n.defaultLocale = "en_US.UTF-8";

    lib.clan-destiny = {
      inherit (self.lib) mkLocalVirtualMac;
      inherit (destiny-core.lib) idFromHostname zoneFromHostname;

      mkContainer =
        containerConfig:
        let
          macvlans = containerConfig.macvlans or interfacesByRole.lan;
          defaultOptions = {
            inherit macvlans;
            ephemeral = true;
            autoStart = true;
            specialArgs = { inherit self; };
          };
        in
        defaultOptions // containerConfig // {
          config =
            { ... }:
            {
              imports = [
                containerConfig.config
                destiny-config.nixosModules.usergroups

                self.nixosModules.avahi
                self.nixosModules.containers
                self.nixosModules.base-pkgs
              ];
              clan-destiny.containers = { inherit macvlans; };
            };
        };
    };

    powerManagement = lib.mkIf pkgs.stdenv.hostPlatform.isx86 {
      powertop.enable = lib.mkDefault true;
      cpuFreqGovernor = lib.mkDefault "ondemand";
    };

    services.zfs.zed = {
      enableMail = true;
      settings = {
        ZED_EMAIL_ADDR = [ "root" ];
        ZED_NOTIFY_VERBOSE = true;
        ZED_NOTIFY_INTERVAL_SECS = 3600;
      };
    };

    services.tailscale.disableTaildrop = true;

    # `destiny-config.lib.domain` is the one definition of the fleet's DNS
    # domain. Every NixOS module reads it back from `networking.domain` rather
    # than from the constant, so a per-machine override stays visible instead
    # of being masked. The backups module asserts that this value agrees with
    # the job table, because a divergence otherwise makes a host match no job
    # and report nothing.
    networking.domain = destiny-config.lib.domain;
    networking.firewall.enable = true;

    time.timeZone = "UTC";
  };
}
