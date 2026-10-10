# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  self,
  ...
}:
let
  inherit (self.inputs) nixpkgs-multiverse;

  cfg = config.clan-destiny.nixpkgs;
in
{
  options.clan-destiny.nixpkgs = {
    unfreePredicates = lib.mkOption {
      description = ''
        The list of unfree package names that are allowed for installation.
      '';
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
    };
    insecurePackages = lib.mkOption {
      description = ''
        The list of insecure package names that are allowed for installation.
      '';
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [ ];
    };
  };

  config.nixpkgs.config =
  let
    allowed = allowList: pkg: builtins.elem (lib.getName pkg) allowList;
  in
  {
    allowUnfreePredicate = allowed cfg.unfreePredicates;
    allowInsecurePredicate = allowed cfg.insecurePackages;
  };

  config.lib.clan-destiny.nixpkgs.multiverse = nixpkgs-multiverse.lib.mkMultiverse {
    # `config.nixpkgs.hostPlatform` rather than `pkgs.stdenv.hostPlatform` to
    # keep this module free of any dependency on the package set it is
    # configuring.
    inherit (config.nixpkgs.hostPlatform) system;
    # The unfree and insecure predicates gate evaluation without entering any
    # derivation, so a package taken from a revision here is still the one
    # cache.nixos.org holds. Overlays are deliberately not threaded through for
    # the opposite reason: they would change derivations inside the revision and
    # cost those cache hits.
    inherit (config.nixpkgs) config;
  };
}
