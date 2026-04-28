{
  lib,
  self,
  ...
}:
let
  inherit (self.lib) diskById;
in
{
  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  # apu2: coreboot + SeaBIOS, no UEFI. Legacy BIOS GRUB on the BIOS boot
  # partition declared in disko.nix.
  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.grub = {
    enable = true;
    device = diskById "ata-Samsung_SSD_850_EVO_mSATA_250GB_S33GNX0H807540M";
    efiSupport = false;
    # Render the grub menu on serial (the apu2 has no video output):
    extraConfig = ''
      serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
      terminal_input serial
      terminal_output serial
    '';
  };

  # Kernel + login prompt on ttyS0:
  boot.kernelParams = [ "console=ttyS0,115200n8" ];
  systemd.services."serial-getty@ttyS0".enable = true;

  clan-destiny.pihole-ftl.enable = true;

  nix.settings = {
    substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
    trusted-substituters = [ "http://nixos-cache-sfo.kalessin.fr/" ];
  };

  services.tailscale.enable = true;
}
