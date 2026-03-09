{ lib, pkgs, self, ... }:
let
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
in
{
  nix = {
    gc = {
      automatic = lib.mkDefault true;
      options = "--delete-older-than 31d";
    } // (if isDarwin then {
      interval = [{ Hour = 3; Minute = 15; Weekday = 7; }];
    } else {
      dates = "03:15";
    });
    nixPath = lib.mkForce [
      "nixpkgs=${self.inputs.nixpkgs}"
    ];
    registry = {
      nixpkgs.flake = self.inputs.nixpkgs;
    };
    settings = {
      allowed-users = [ "root" ];
      experimental-features = [
        "nix-command"
        "flakes"
        "pipe-operators"
      ];
      substituters = [
        "https://devenv.cachix.org/"
      ];
      trusted-public-keys = [
        "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
      ];
    } // lib.optionalAttrs (!isDarwin) {
      max-jobs = "auto";
      auto-optimise-store = true;
    };
  } // lib.optionalAttrs isDarwin {
    optimise = {
      automatic = true;
      interval = [{ Hour = 6; Minute = 7; Weekday = 6; }];
    };
  };
}
