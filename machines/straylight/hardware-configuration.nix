{ lib, self, ... }:
let
  inherit (self.inputs) nixos-apple-silicon;

  MiB = n: n * 1024 * 1024;
  GiB = n: MiB (n * 1024);

  arcMax = GiB 3;
  arcSysFree = MiB 768;

  zramPercent = 40;
in
{
  imports = [
    nixos-apple-silicon.nixosModules.apple-silicon-support
  ];

  nixpkgs.hostPlatform = lib.mkForce "aarch64-linux";

  hardware.asahi.enable = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = false;

  boot.extraModprobeConfig = ''
    options zfs zfs_arc_max=${toString arcMax}
    options zfs zfs_arc_sys_free=${toString arcSysFree}
  '';

  boot.kernel.sysctl."vm.swappiness" = 150;

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = zramPercent;
    priority = 100; # prefer zram over the on-disk swap
  };
}
