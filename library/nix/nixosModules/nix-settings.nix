# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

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
        "auto-allocate-uids"
        "nix-command"
        "flakes"
        "pipe-operators"
      ] ++ lib.optional (!isDarwin) "cgroups"; # required for uid-range
      auto-allocate-uids = true;
      system-features = [
        "uid-range" # see auto-allocate-uids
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
