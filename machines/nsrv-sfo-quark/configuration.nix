{ lib, ... }:
{
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostId = "ee918640";
  networking.useDHCP = true;

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  nix.settings = {
    substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
    trusted-substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
  };

  services.tailscale.enable = true;
}
