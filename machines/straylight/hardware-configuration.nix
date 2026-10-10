# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ lib, self, ... }:
let
  inherit (self.inputs) nixos-apple-silicon;

  MiB = n: n * 1024 * 1024;
  GiB = n: MiB (n * 1024);

  # The ARC target can never go below arcMin. It must stay comfortably above
  # the metadata pinned by cached znodes and dnodes (~230 MiB measured under
  # normal desktop load), otherwise arc_evict decides on every pass that
  # pinned metadata exceeds 3/4 of its metadata target and dispatches
  # arc_prune for each mounted dataset, which spins at 100% CPU for nothing.
  # 2 GiB was validated live: 55 arc_prune dispatches/s dropped to 0.
  arcMin = GiB 2;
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
  hardware.asahi.avd.vaapi-support = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = false;

  boot.extraModprobeConfig = ''
    options zfs zfs_arc_min=${toString arcMin}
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
