# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      # TODO: setup a script to populate secrets.yaml, maybe you could directly
      # use the script from distrobox so that it wraps `esphome` which didn't
      # seem to work with nixpkgs.
      devShells.esphome = pkgs.mkShell {
        propagatedBuildInputs = [
        ];
      };
    };
}
