# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The flake-level data of the continuous integration modules, exposed as
# `flake.lib.ci`: the generator names and the ownership table.
{
  lib,
  inputs,
  self,
}:
{
  generators = import ./generators.nix { inherit lib; };
  ownership = import ./ownership.nix { inherit lib inputs self; };
}
