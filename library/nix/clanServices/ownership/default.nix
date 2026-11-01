# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Machine ownership, as inventory role settings: the owner, the accepted
# signing policies and the system double of each machine.
#
# The service declares the role interface and emits no module.
# `library/nix/ci/ownership.nix` reads the settings at the flake level.
{ ... }:
{
  _class = "clan.service";
  manifest.name = "clan-destiny/ownership";
  manifest.description = "Who owns a machine, and what that machine trusts";
  manifest.readme = builtins.readFile ./README.md;
  manifest.categories = [ "Utility" ];

  roles.machine = {
    description = ''
      A machine whose ownership is recorded. Every machine of the clan takes
      this role, also the machines that are not deployed to.
    '';
    interface =
      { lib, ... }:
      {
        options = {
          owner = lib.mkOption {
            description = ''
              The login of the person who owns this machine, or null for a
              shared machine. The owner can push a branch under their own
              prefix and deploy it to this machine. A shared machine accepts
              only the `admin` signing policy.

              The value becomes a policy name, a key name, a generator name
              and a git reference prefix, so it must be a login.
            '';
            type = with lib.types; nullOr (strMatching "[a-z_][a-z0-9_-]{0,30}");
            default = null;
          };
          acceptedSigningPolicies = lib.mkOption {
            description = ''
              The signing policies whose closures this machine activates. The
              machine accepts the keys of these policies and no other keys.

              Null gives the policy of the owner and `admin` for an owned
              machine, and `admin` for a shared machine.

              To refuse deployments signed by the administrator, an owner
              lists only their own policy.
            '';
            type = with lib.types; nullOr (listOf nonEmptyStr);
            default = null;
          };
          system = lib.mkOption {
            description = ''
              The nix system double that the closure of this machine is built
              for, for example `x86_64-linux`.

              Set it to the `nixpkgs.hostPlatform` of the machine. Nothing
              else records it, and a wrong value is not detected.
            '';
            type = with lib.types; nullOr nonEmptyStr;
            default = null;
          };
        };
      };
  };
}
