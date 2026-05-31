{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.gaming;
in
{
  options.clan-destiny.gaming = {
    enable = lib.mkEnableOption "the Lutris/Steam gaming stack with Gamescope and GameMode";
    users = lib.mkOption {
      description = "Users to add to the `gamemode` group so GameMode can renice their games.";
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
      example = [ "kal" ];
    };
  };

  config = lib.mkIf cfg.enable {
    # Unfree names pulled in by the gaming stack (matched by `lib.getName`). The
    # system predicate also covers home-manager's `home.packages` (home-kal.nix
    # copies `nixpkgs.config` in), but everything here is system-level.
    clan-destiny.nixpkgs.unfreePredicates = [
      "steam"
      "steam-unwrapped"
      "steam-original"
      "steam-run"
      "proton-ge-bin"
    ];

    programs.steam = {
      enable = true; # also turns on hardware.graphics + 32-bit support
      gamescopeSession.enable = true; # adds a "Steam (gamescope)" session
      extraCompatPackages = [ pkgs.proton-ge-bin ];
      remotePlay.openFirewall = false; # we stream via Sunshine, not Steam Remote Play
    };
    programs.gamescope = {
      enable = true;
      capSysNice = true;
    };
    programs.gamemode = {
      enable = true;
      enableRenice = true;
    };

    environment.systemPackages = with pkgs; [
      lutris
      mangohud
      protonup-qt
    ];

    # Explicit (programs.steam already forces this on) -- 32-bit Mesa for
    # Lutris/Wine titles on the RX 9070.
    hardware.graphics.enable32Bit = true;

    # `programs.gamemode` creates the `gamemode` group (dynamic GID) but adds no
    # users; membership is what lets gamemoded (CAP_SYS_NICE) renice games.
    users.users = lib.genAttrs cfg.users (_: { extraGroups = [ "gamemode" ]; });
  };
}
