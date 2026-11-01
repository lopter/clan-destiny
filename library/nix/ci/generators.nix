# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The names of the clan vars generators of the continuous integration modules,
# exposed as `flake.lib.ci.generators`.
#
# A name is here when more than one reader must spell it, and when some
# readers are not NixOS modules. The definition of each generator stays in the
# module that declares it, because a definition needs `pkgs`.
{ ... }:
{
  # The read-only git credential. `ci/git-credential.nix` declares it. The
  # evaluator and the signer read its private half.
  ciGitKey = "clan-destiny-ci-git-key";

  # The certificate of the authority that issues the certificate of the
  # buildbot master's worker listener.
  buildbotCommon = "clan-destiny-buildbot-common";

  # The password of a worker on the buildbot master. The master and the worker
  # both need the value, so the name carries the worker.
  buildbotWorkerPassword = worker: "clan-destiny-buildbot-worker-${worker}";

  # The password of the change source of the buildbot master. The master module
  # declares it, and the gitolite hook on the same host reads it.
  buildbotChangeSource = "clan-destiny-buildbot-change-source";

  # The two keypairs whose forced command is the deploy agent. A shared
  # generator gives the same files to every machine that declares it. Thus one
  # generator for both keys would put the private half of the master on the
  # build host.
  deployActivateKey = "clan-destiny-deploy-activate-key";
  deployRegisterRootKey = "clan-destiny-deploy-register-root-key";

  # The two ssh keypairs between the build host and the host of the signer,
  # one for each direction, for the same reason.
  #
  # The forced command of `signerSignRequestKey` on the host of the signer is
  # the signer. The forced command of `signerBuildHostKey` on the build host is
  # `clan-destiny-signer-store`.
  signerSignRequestKey = "clan-destiny-signer-sign-request-key";
  signerBuildHostKey = "clan-destiny-signer-build-host-key";

  # One signing keypair for each policy and each version. A key rotation adds a
  # generator. It does not generate a key again in place.
  signingPolicyKey = policy: version: "clan-destiny-signing-policy-${policy}-${toString version}";
}
