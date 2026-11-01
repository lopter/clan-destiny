# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The helpers for the shared ssh keypairs of the continuous integration
# modules, exposed as `config.lib.clan-destiny.ci-deploy-keys`.
#
# This module defines only `config.lib`. Import it on every machine, also
# when the deploy agent is not imported. The master, the worker and the
# signer use `mkKeyGenerator`.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  clanLib = self.inputs.clan-core.clanLib;
in
{
  lib.clan-destiny.ci-deploy-keys = {
    # The public half of a shared keypair. A public shared var is in the
    # repository in clear text, so every machine can read it, also when only
    # the holder of the private half declares the generator.
    # `clanLib.getPublicValue` knows the file layout of the vars.
    #
    # The value goes into an `authorized_keys` line, so remove the trailing
    # newline.
    publicKeyOf =
      generator:
      lib.removeSuffix "\n" (
        clanLib.getPublicValue {
          flake = config.clan.core.settings.directory;
          inherit generator;
          file = "publicKey";
          default = throw (
            "clan-destiny.ci.deploy-keys: the public half of ${generator} has not "
            + "been generated, so no machine can be told which key may reach it. "
            + "Run `clan vars generate` on the branch that holds the vars, then "
            + "commit the result: an untracked file is not in the flake and reads "
            + "exactly like a missing one."
          );
        }
      );

    # The ed25519 keypair generator of the module that holds the private half.
    mkKeyGenerator = owner: {
      share = true;
      files = {
        publicKey.secret = false;
        privateKey = {
          inherit owner;
          mode = "0400";
        };
      };
      runtimeInputs = [ pkgs.openssh ];
      script = ''
        ssh-keygen -t ed25519 -N "" -C "" -f "$out/key"
        mv "$out/key" "$out/privateKey"
        mv "$out/key.pub" "$out/publicKey"
      '';
    };
  };
}
