# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (self.inputs) nixos-hardware;

  MiB = n: n * 1024 * 1024;
  GiB = n: MiB (n * 1024);

  # Same reasoning as on straylight: the ARC target can never go below arcMin,
  # and it must stay comfortably above the metadata pinned by cached znodes and
  # dnodes, otherwise arc_evict decides on every pass that pinned metadata
  # exceeds 3/4 of its metadata target and dispatches arc_prune for each
  # mounted dataset, which spins at 100% CPU for nothing.
  arcMin = GiB 2;
  arcMax = GiB 3;
  arcSysFree = MiB 768;

  zramPercent = 40;
in
{
  imports = [
    nixos-hardware.nixosModules.lenovo-thinkpad-t480s
  ];

  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  # UHD 620 (Kaby Lake-R) decodes H.264 + HEVC Main/Main10 up to 4K through the
  # iHD VAAPI driver. Verify with `vainfo` (expect VAProfileHEVCMain/Main10 +
  # VAEntrypointVLD).
  hardware.graphics = {
    enable = true;
    extraPackages = [ pkgs.intel-media-driver ];
  };
  environment.sessionVariables.LIBVA_DRIVER_NAME = "iHD";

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
