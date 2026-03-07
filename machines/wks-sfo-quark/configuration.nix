{
  config,
  lib,
  self,
  ...
}:
let
  inherit (self.inputs) destiny-config nixos-hardware;
  inherit (config.clan-destiny.typed-tags) knownHosts;

  familyUserNames = builtins.attrNames destiny-config.lib.usergroups.familyUsers;
in
{
  imports = [
    nixos-hardware.nixosModules.apple-t2

    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  hardware.apple-t2.firmware.enable = true;

  # The T2 module provides its own patched kernel, do not override it.
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = true;

  networking.hostId = "de30c262";

  clan-destiny = {
    nixpkgs.unfreePredicates = [ "brcm-firmware" "brcm-firmware-sonoma-zstd" ];
    usergroups.createNormalUsers = familyUserNames;
    vault-client.enable = true;
    remote-builder-client = {
      enable = true;
      servers = {
        wks-sfo-wintermute = {
          sshHostname = knownHosts.wks-sfo-wintermute.endPoint;
          systems = [
            "aarch64-linux"
            "x86_64-linux"
          ];
          supportedFeatures = [
            "nixos-test"
            "benchmark"
            "big-parallel"
            "kvm"
          ];
          maxJobs = 32;
        };
      };
    };
  };

  nix.settings.max-jobs = 0; # remote builds only

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
