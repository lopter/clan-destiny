{ lib, self, ... }:
let
  inherit (self.inputs) nixos-apple-silicon;
in
{
  imports = [
    nixos-apple-silicon.nixosModules.apple-silicon-support
  ];

  nixpkgs.hostPlatform = lib.mkForce "aarch64-linux";

  hardware.asahi.enable = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = false;
}
