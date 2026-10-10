# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ pkgs, ... }:
{
  clan-destiny.nixpkgs.unfreePredicates = [
    "corefonts"
    "vista-fonts"
  ];

  fonts.packages = with pkgs; [
    corefonts
    inconsolata
    jetbrains-mono
    nerd-fonts.bitstream-vera-sans-mono
    nerd-fonts.fira-mono
    nerd-fonts.inconsolata
    nerd-fonts.monofur
    freefont_ttf
    vista-fonts
  ];
}
