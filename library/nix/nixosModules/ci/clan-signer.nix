# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The signer: the signing-policy keys, the table that gives the policy of each
# reference, and the forced command that signs.
#
# The signer matches the reference against the table, resolves it to a commit,
# reads the evaluation record of that commit, and signs only the path of the
# record for the requested machine. It does not trust the caller, so a
# compromise of the buildbot master or of the build worker cannot make a
# signature.
#
# The signer has its own host, where the master drives no worker. No service
# listens for it: sshd runs it as the forced command of the key of the build
# host, once for each request.
#
# The closure stays on the build host. The signer opens the store of the build
# host over `ssh-ng` with its own key, and checks the host key. The party that
# answers for the store chooses the hash that the signature covers, so that
# party must not be the caller.
#
# The signer must not evaluate. An evaluation runs the pushed tree, and this
# account can read the signing keys. The signer trusts the evaluator for the
# path of a commit, and refuses a reference that moves between the two
# resolutions.
#
# Only this host declares the key generators. `ci/ownership.nix` reads the
# public halves.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.clan-signer;
  ownership = self.lib.ci.ownership;
  generators = self.lib.ci.generators;
  cfgGitCredential = config.lib.clan-destiny.ci.git-credential;
  cfgSignerStore = config.lib.clan-destiny.ci.clan-signer-store;
  inherit (config.lib.clan-destiny.ci.deploy-agent) publicKeyOf mkKeyGenerator;
  inherit (self.inputs.destiny-core.lib) attrsToEnvironmentString;
  inherit (config.clan-destiny.typed-tags) knownHosts;
  inherit (config.lib.clan-destiny) usergroups;
  inherit (config.networking) hostName;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  # One account for every policy.
  #
  # The account has no home, so its home is `/var/empty`. Nothing that the
  # forced command runs needs a home. Without a home, nothing that runs as
  # this account can add a `~/.ssh/authorized_keys`, and so give itself a key
  # without a forced command.
  user = "clan-signer";

  keyGeneratorOf = generators.signingPolicyKey;
  inherit (ownership) keyNameOf;

  # Only the live versions. A retired or revoked version has no generator on
  # this host, so sops removes its private half at the next activation.
  versionsOf = ownership.liveVersionsOf;

  signerBuildHostKeyVars = config.clan.core.vars.generators.${generators.signerBuildHostKey};

  # A policy that reaches no machine gets no row, because `validate-config`
  # refuses an empty machine set. An unknown policy also gets no row, so that
  # the assertion below reports it.
  policiesHere = lib.filter (
    policy: (ownership.byPolicy.${policy} or { machines = [ ]; }).machines != [ ]
  ) cfg.signingPolicies;

  mkGenerator =
    policy: version:
    let
      keyName = keyNameOf policy version;
    in
    {
      share = true;
      files."public-key".secret = false;
      files."secret-key" = {
        # One owner for the keys of all the policies.
        owner = user;
        mode = "0400";
      };
      runtimeInputs = [
        pkgs.gawk
        pkgs.nix
      ];
      # Remove the surrounding whitespace. The public half goes into
      # `trusted-public-keys` and into the accepted keys of the targets, where
      # whitespace makes every verification fail. Use `printf "%s"`, because
      # `print` adds a newline that `nix-store` did not write.
      script = ''
        trim() { awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); printf "%s", $0 }'; }

        nix-store --generate-binary-cache-key ${keyName} secret-key public-key

        trim <secret-key >"$out/secret-key"
        trim <public-key >"$out/public-key"
      '';
    };

  secretKeyPathOf =
    policy: version:
    config.clan.core.vars.generators.${keyGeneratorOf policy version}.files."secret-key".path;

  # Only the row that the reference selects gives a key file. One account
  # reads the keys of all the policies, so this table keeps a request for one
  # policy away from the key of another policy.
  #
  # The key fields are lists: during a rotation, a policy has two live versions
  # and the signer signs with both. Keep the order of `policyKeyVersions`. The
  # master and the targets read the versions in the same order.
  policyRow = policy: {
    policyName = policy;
    inherit (ownership.byPolicy.${policy}) refRule machines;
    keyNames = map (keyNameOf policy) (versionsOf policy);
    secretKeyPaths = map (secretKeyPathOf policy) (versionsOf policy);
  };

  # `validate-config` refuses two rules that overlap, and a name, a key name
  # or a key path that is written twice. Thus a wrong table fails the build.
  # It does not look at the files, because a nix build has no secrets.
  configFile = cfg.package.writeConfig {
    name = "clan-signer.json";
    config = {
      # The signer resolves the reference itself, for each request. If it
      # used the resolution of the evaluator, it would trust the master, which
      # asked the evaluator.
      inherit (ownership) repository;
      # The build host. Use the name of the host key table, because the host
      # key check is strict.
      buildHost = {
        host = knownHosts.${cfg.buildHost}.endPoint;
        inherit (cfgSignerStore) user;
        identityPath = signerBuildHostKeyVars.files.privateKey.path;
        inherit (cfg) knownHostsPath connectTimeoutSec;
      };
      inherit (cfg) lsRemoteTimeoutSec recordTimeoutSec signTimeoutSec;
      policies = map policyRow policiesHere;
    };
  };

  # sshd gives no environment to a forced command, so a script sets the git
  # environment. The configuration is a store path, because the system profile
  # changes during a switch.
  exportGitEnvironment = attrsToEnvironmentString {
    export = true;
    attrs = cfgGitCredential.environment;
  };

  serveCommand = pkgs.writeShellScript "clan-signer-serve" ''
    ${exportGitEnvironment}
    exec ${cfg.package}/bin/clan-destiny-signer --config ${configFile} serve
  '';

  # For an operator, as this account: for example `clan-destiny-signer check`
  # after a deployment.
  operatorCommand = pkgs.writeShellScriptBin "clan-destiny-signer" ''
    ${exportGitEnvironment}
    exec ${cfg.package}/bin/clan-destiny-signer --config ${configFile} "$@"
  '';

  # The maximum time of one sign request on this host. The sign step of the
  # master gives the session `SIGN_DEADLINE_SEC` (in its `factories/machine.py`).
  # The refusal of the signer must arrive before that deadline.
  requestBudgetSec =
    cfg.lsRemoteTimeoutSec + cfg.recordTimeoutSec + cfg.signTimeoutSec + 2 * cfg.connectTimeoutSec;
  callerDeadlineSec = 1200;

  # There is no `from=`. The forced command and the signer limit what the key
  # can do.
  authorizedKeyLine = "restrict,command=\"${serveCommand}\" ${publicKeyOf generators.signerSignRequestKey}";

  # Read `signingPolicies`, not `policiesHere`, which has no unknown policy.
  unknownPolicies = lib.filter (policy: !(lib.elem policy ownership.policies)) cfg.signingPolicies;
in
{
  options.clan-destiny.ci.clan-signer = {
    enable = lib.mkEnableOption ''
      the signer on this host. The host then holds the private keys of its
      signing policies. It must not be the build host
    '';

    signingPolicies = lib.mkOption {
      description = ''
        The signing policies of this host. The default is every policy that
        the ownership table signs. To move a policy to its own host, run a
        second signer with a table of one row.

        A policy that reaches no machine gets no row.
      '';
      type = with lib.types; listOf nonEmptyStr;
      default = ownership.signedPolicies;
      defaultText = lib.literalMD "`signedPolicies` of `clan-destiny.ci.ownership`";
    };

    package = lib.mkOption {
      description = ''
        The package of the signer. It also contains the build host half,
        `clan-destiny-signer-store`. It does not contain buildbot.
      '';
      type = lib.types.package;
      default = destiny-core'.buildbot-signer;
      defaultText = lib.literalMD "the signer package from destiny-core";
    };

    buildHost = lib.mkOption {
      description = ''
        The machine whose store holds the closures, and whose evaluator holds
        the records. The signer connects to it as `clan-signer-store`, and
        checks its host key against the host key table.
      '';
      type = lib.types.nonEmptyStr;
      default = ownership.buildHost;
      defaultText = lib.literalMD "`buildHost` of `clan-destiny.ci.ownership`";
    };

    knownHostsPath = lib.mkOption {
      description = ''
        The host key file for the build host. The ssh module writes it from
        the host key table of the fleet.
      '';
      type = lib.types.path;
      default = "/etc/ssh/ssh_known_hosts";
    };

    lsRemoteTimeoutSec = lib.mkOption {
      description = ''
        The maximum time of a reference resolution, in seconds. sshd gives a
        forced command no deadline.
      '';
      type = lib.types.ints.positive;
      default = 15;
    };

    connectTimeoutSec = lib.mkOption {
      description = ''
        How long ssh waits for the build host, in seconds.
      '';
      type = lib.types.ints.positive;
      default = 10;
    };

    recordTimeoutSec = lib.mkOption {
      description = "The maximum time to read one record from the build host, in seconds.";
      type = lib.types.ints.positive;
      default = 30;
    };

    signTimeoutSec = lib.mkOption {
      description = ''
        The maximum time of the signatures of one request, in seconds, for all
        the keys of the policy. Over `ssh-ng`, each path of the closure is one
        round trip to read and one to sign.
      '';
      type = lib.types.ints.positive;
      default = 900;
    };
  };

  config = lib.mkMerge [
    {
      # The account that the master connects to.
      lib.clan-destiny.ci.clan-signer = {
        inherit user;
      };
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = unknownPolicies == [ ];
          message = ''
            clan-destiny.ci.clan-signer: these signing policies are not named by
            the ownership table:
            ${lib.concatStringsSep ", " unknownPolicies}.
            A row for a policy no machine accepts can only ever produce a
            signature nothing verifies. Remove it from
            `clan-destiny.ci.clan-signer.signingPolicies`, or give it machines in
            the ownership instance.
          '';
        }
        {
          assertion = cfg.buildHost != hostName && !config.clan-destiny.ci.buildbot-worker.enable;
          message = ''
            clan-destiny.ci.clan-signer: ${hostName} holds the signing keys and
            is also a build host. The orchestrator is assumed compromised, and it
            has command execution on every host it drives a worker on; the keys
            are on a host of their own so that the one account it reaches is not
            one privilege escalation away from them. Move the signer, or the
            worker.
          '';
        }
        {
          assertion = !config.clan-destiny.ci.buildbot-master.enable;
          message = ''
            clan-destiny.ci.clan-signer: ${hostName} holds the signing keys and
            runs the buildbot master. The master is the component this design
            assumes compromised, and here a compromise of it would be one
            privilege escalation from every signing key. Move the signer, or the
            master.
          '';
        }
        {
          assertion = !config.clan-destiny.ci.clan-evaluator.enable;
          message = ''
            clan-destiny.ci.clan-signer: ${hostName} holds the signing keys and
            runs the evaluator. The evaluator runs the code of every push,
            every machine owner's included, and the signer does not evaluate so
            that no pushed code runs where the keys are. Move the signer, or the
            evaluator.
          '';
        }
        {
          assertion = ownership.policiesOf hostName == [ ownership.adminPolicy ];
          message = ''
            clan-destiny.ci.clan-signer: ${hostName} holds every signing key and
            accepts closures signed under
            ${lib.concatStringsSep ", " (ownership.policiesOf hostName)}.
            Whoever may have a closure activated here holds the whole roster, so
            this host accepts the ${ownership.adminPolicy} policy and no other:
            give its ownership row no owner and no other accepted policy.
          '';
        }
        {
          assertion = requestBudgetSec < callerDeadlineSec;
          message = ''
            clan-destiny.ci.clan-signer: a sign request may take
            ${toString requestBudgetSec} seconds here (lsRemoteTimeoutSec +
            recordTimeoutSec + signTimeoutSec + 2 * connectTimeoutSec), and the
            orchestrator's sign step gives the session
            ${toString callerDeadlineSec}. The caller would read a closed
            session instead of the signer's refusal. Lower the budgets, or
            raise the step's deadline together with this figure.
          '';
        }
        {
          assertion = (knownHosts.${cfg.buildHost} or { }).endPoint or null != null;
          message = ''
            clan-destiny.ci.clan-signer: the build host ${cfg.buildHost} has no
            `endPoint` in the host key table, so the signer has no name to dial
            that a strict host key check would accept.
          '';
        }
      ];

      clan-destiny.ci.git-credential.enable = true;

      environment.systemPackages = [ operatorCommand ];

      clan.core.vars.generators =
        lib.listToAttrs (
          lib.concatMap (
            policy:
            map (version: lib.nameValuePair (keyGeneratorOf policy version) (mkGenerator policy version)) (
              versionsOf policy
            )
          ) policiesHere
        )
        // {
          # The private half of the key of the signer for the build host. Only
          # this host declares it, so only this host gets it.
          ${generators.signerBuildHostKey} = mkKeyGenerator user;
        };

      # Not an allowed nix user: the signer never connects to the daemon of
      # this host. `nix store sign --store ssh-ng://…` uses the store of the
      # build host.
      users = {
        groups.${user}.gid = lib.mkForce usergroups.users.${user}.gid;
        users.${user} = {
          uid = lib.mkForce usergroups.users.${user}.uid;
          group = user;
          # The read-only git credential, for `git ls-remote`.
          extraGroups = [ cfgGitCredential.group ];
          isSystemUser = true;
          # sshd runs a forced command through the shell of the account, and
          # the default shell refuses every session.
          shell = pkgs.bash;
          openssh.authorizedKeys.keys = [ authorizedKeyLine ];
        };
      };
    })
  ];
}
