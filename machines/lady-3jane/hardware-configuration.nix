# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, ... }:
{
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  # Hardware HEVC decode for Moonlight (moonlight-qt ships via home-kal-linux).
  # UHD 620 (Kaby Lake-R) decodes H.264 + HEVC Main/Main10 up to 4K via the iHD
  # VAAPI driver; it cannot decode AV1, so stream HEVC. Verify with `vainfo`
  # (expect VAProfileHEVCMain/Main10 + VAEntrypointVLD).
  hardware.graphics = {
    enable = true;
    extraPackages = [ pkgs.intel-media-driver ];
  };
  environment.sessionVariables.LIBVA_DRIVER_NAME = "iHD";
}
