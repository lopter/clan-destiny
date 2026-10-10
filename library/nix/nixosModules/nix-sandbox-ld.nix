# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ config, lib, pkgs, ... }:
let
  cfg = config.clan-destiny.nix-sandbox-ld;

  libDir = pkgs.stdenv.hostPlatform.libDir;
  ldsoBasename = builtins.unsafeDiscardStringContext (
    lib.last (lib.splitString "/" pkgs.stdenv.cc.bintools.dynamicLinker)
  );

  # Self-contained library directory: copies (dereferences) all library files
  # into a flat structure so that they resolve within the Nix build sandbox.
  #
  # A buildEnv would create symlinks into /nix/store, but the sandbox only
  # mounts store paths in the derivation's input closure — those symlink
  # targets would dangle.
  sandboxLibraries = pkgs.runCommand "nix-sandbox-ld-libs" { } ''
    mkdir -p $out/lib

    ${lib.concatMapStringsSep "\n" (pkg: ''
      if [ -d "${lib.getLib pkg}/lib" ]; then
        cp -rL --no-clobber "${lib.getLib pkg}"/lib/*.so* $out/lib/ 2>/dev/null || true
      fi
    '') cfg.libraries}

    # The real dynamic linker, matching nix-ld's DEFAULT_NIX_LD fallback
    # (/run/current-system/sw/share/nix-ld/lib/ld.so):
    cp -L ${pkgs.stdenv.cc.bintools.dynamicLinker} $out/lib/ld.so
  '';
in
{
  options.clan-destiny.nix-sandbox-ld = {
    enable = lib.mkEnableOption "Expose nix-ld inside the Nix build sandbox";

    libraries = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      description = ''
        Libraries made available to unpatched ELF binaries running inside the
        Nix build sandbox via nix-ld.

        These libraries are copied (dereferenced) into a self-contained
        derivation so that they resolve inside the sandbox without requiring
        their original store paths to be in the build's input closure.
      '';
      default = with pkgs; [
        zlib
        zstd
        stdenv.cc.cc
        curl
        openssl
        attr
        libssh
        bzip2
        libxml2
        acl
        libsodium
        util-linux
        xz
        systemd
      ];
      defaultText = lib.literalExpression ''
        Same base set as programs.nix-ld.libraries in nixpkgs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.programs.nix-ld.enable;
        message = "clan-destiny.nix-sandbox-ld requires programs.nix-ld.enable = true (the host must also have the FHS linker symlink).";
      }
    ];

    nix.settings.extra-sandbox-paths = [
      # nix-ld binary at the FHS dynamic linker path, so execve() of unpatched
      # ELF binaries in the sandbox lands on the nix-ld shim:
      "/${libDir}/${ldsoBasename}=${config.programs.nix-ld.package}/bin/nix-ld"

      # Self-contained library directory at nix-ld's hardcoded fallback path.
      # When NIX_LD and NIX_LD_LIBRARY_PATH are unset (as in the sandbox),
      # nix-ld reads DEFAULT_NIX_LD from
      # /run/current-system/sw/share/nix-ld/lib/ld.so and
      # DEFAULT_NIX_LD_LIBRARY_PATH from
      # /run/current-system/sw/share/nix-ld/lib:
      "/run/current-system/sw/share/nix-ld=${sandboxLibraries}"
    ];
  };
}
