{
  config,
  lib,
  self,
  ...
}:
let
  inherit (self.inputs) nixpkgs-multiverse;

  cfg = config.clan-destiny.nixpkgs;

  multiverse = nixpkgs-multiverse.lib.mkMultiverse {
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
    stable.release = lib.mkOption {
      description = ''
        The nixpkgs revision `stable.pkgs` holds: a NixOS release such as
        "26.05", which follows that channel as nixpkgs-multiverse recorded it
        when that input was last updated, or any other nixpkgs-multiverse
        selector (a YYYY-MM-DD date, or a commit) for a revision that cannot
        move at all.
      '';
      type = lib.types.nonEmptyStr;
      default = "26.05";
    };
    stable.pkgs = lib.mkOption {
      description = ''
        The `stable.release` package set, to take `stable.packages` out of.
        Only top-level attributes are available: nested sets such as
        `kdePackages` are not in nixpkgs-multiverse's index. Reading this
        fetches that release, so machines that pin nothing never do.
      '';
      type = lib.types.pkgs;
      readOnly = true;
    };
    stable.packages = lib.mkOption {
      description = ''
        Packages to install from `stable.release` rather than from
        nixos-unstable, for the ones that are broken on nixos-unstable: the
        attribute name being replaced, and the derivation to use instead,
        normally one out of `stable.pkgs`.

        Consumers opt in one package at a time, spelling it
        `stable.packages.<name> or <name>`, so what is pinned here reaches
        nothing else and stays substitutable from cache.nixos.org.
      '';
      type = lib.types.attrsOf lib.types.package;
      default = { };
      example = lib.literalExpression ''
        with config.clan-destiny.nixpkgs.stable.pkgs; {
          libreoffice-qt = libreoffice-qt-fresh;
        }
      '';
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

  config.clan-destiny.nixpkgs.stable.pkgs = multiverse.at cfg.stable.release;
}
