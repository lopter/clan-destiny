{ self, config, lib, ... }:
let
  inherit (self.inputs) destiny-core home-manager;
  inherit (config.clan-destiny.typed-tags) knownHosts;
  hostName = config.networking.hostName;
  hostDetails = knownHosts.${hostName};
in
{
  imports = [
    home-manager.darwinModules.home-manager

    self.darwinModules.home-kal
    self.darwinModules.home-kal-darwin
    self.darwinModules.nix-settings
    self.darwinModules.nixpkgs
    self.darwinModules.remote-builder
    self.darwinModules.syncthing-users-vars
    self.darwinModules.typed-tags
  ];

  # Replicated from shared.nix:
  nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");
  clan.core = {
    networking.targetHost = "kal@${hostDetails.endPoint}";
  };

  # Replicated from ssh.nix:
  programs.ssh.knownHosts =
    let
      cleanAttrs = _: details: {
        inherit (details) hostNames;
        publicKey = details.sshPubKey;
      };
    in
      lib.pipe knownHosts [
        (lib.filterAttrs (_: details: details.sshPubKey != null))
        (builtins.mapAttrs cleanAttrs)
      ];

  clan-destiny.remote-builder-client = {
    enable = true;
    servers = {
      trifle-nebula = {
        sshHostname = knownHosts.trifle-nebula.endPoint;
        # x86_64-linux native; aarch64-linux via binfmt (boot.binfmt.emulatedSystems).
        systems = [ "x86_64-linux" "aarch64-linux" ];
        supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
        maxJobs = 32;
      };
    };
  };

  nixpkgs.hostPlatform = "aarch64-darwin";

  # The nix-darwin linux-builder runs a NixOS VM via QEMU with accel=hvf.
  # QEMU >= 11.0 aborts in hvf_arch_init_vcpu (g_assert at sysreg.c.inc:149,
  # HV_SYS_REG_SMCR_EL1 != the expected SME2 encoding) on any host running
  # macOS >= 15.2, because nixpkgs builds QEMU against the macOS 14.4 SDK,
  # which carries Apple's pre-26 (invalid) hv_sys_reg_t enum values. genie is
  # on macOS 26, so the builder crash-loops under launchd KeepAlive. We rely on
  # trifle-nebula (x86_64-linux native, aarch64-linux via binfmt) instead.

  system.configurationRevision = self.rev or self.dirtyRev or null;
  system.stateVersion = 6;
}
