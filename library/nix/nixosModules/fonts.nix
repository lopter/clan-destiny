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
