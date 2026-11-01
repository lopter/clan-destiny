# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The deploy agent: the privileged step of a deployment, and the policy that
# decides if a closure can run on this machine.
#
# `switch-to-configuration` runs code from the closure, so the agent checks
# where the closure comes from. The policy comes from the configuration of
# this machine. The caller gives only a store path, an action and a request
# identifier. The agent refuses a request that also makes a claim about the
# machine, the reference, the policy or the signer.
#
# Two keys reach the agent, each with its own forced command. The key that can
# activate a system is not on the build host. The key of the build host can
# only pin a garbage collection root on a cache host.
#
# The agent keeps two key sets apart. The accepted keys are the live keys of
# the policies of this machine, and they authorize an activation. The
# integrity keys are the live and retired keys of all the policies, and the
# key of the upstream cache. They only show that the bytes of a path are
# intact.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.deploy-agent;
  ownership = self.lib.ci.ownership;
  cfgHarmonia = config.clan-destiny.ci.harmonia;
  inherit (config.lib.clan-destiny) usergroups;
  inherit (config.networking) hostName;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};
  clanLib = self.inputs.clan-core.clanLib;

  agent = "${cfg.package}/bin/clan-destiny-deploy-agent";

  inherit (self.lib.ci.generators) deployActivateKey deployRegisterRootKey;

  # The public half of a shared keypair. A public shared var is in the
  # repository in clear text, so every machine can read it, also when only the
  # holder of the private half declares the generator.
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
          "clan-destiny.ci.deploy-agent: the public half of ${generator} has not "
          + "been generated, so no machine can be told which key may reach its "
          + "agent. Run `clan vars generate` on the branch that holds the vars, "
          + "then commit the result: an untracked file is not in the flake and "
          + "reads exactly like a missing one."
        );
      }
    );

  acceptedKeys = ownership.acceptedKeysOf hostName;

  upstreamCacheKey = "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=";

  # The machines of the zone of this receiver, each with its own accepted keys.
  # A root decides if a closure can be stored here for that machine, so the
  # keys of that machine apply, not the keys of the receiver.
  zoneMachines = lib.genAttrs (ownership.zoneMachinesOf hostName) ownership.acceptedKeysOf;
  isReceiver = ownership.isReceiver hostName;

  receiver = ownership.receiverOf hostName;
  zoneCacheUrl = if receiver == null then null else cfgHarmonia.urlByReceiver.${receiver} or null;
  # The store of a cache host is its zone cache, so it is not its own
  # substituter.
  servesItself = receiver == hostName;

  # The command uses the store path of the agent and of its configuration, not
  # `/run/current-system/sw/bin`, because that link changes during a switch.
  #
  # There is no `from=`. The forced command and the agent limit what the key
  # can do, and an address pattern adds no integrity.
  authorizedKeyLine =
    {
      operations,
      publicKey,
    }:
    let
      allow = lib.concatMapStringsSep " " (operation: "--allow ${operation}") operations;
    in
    "restrict,command=\"${agent} --config ${policyFile} serve ${allow}\" ${publicKey}";

  # `name` is the nix key name, and `policyName` is the signing policy of the
  # key.
  keyTable = map (entry: {
    inherit (entry) name key;
    policyName = entry.policy;
  });

  policyFile = cfg.package.writeConfig {
    name = "clan-destiny-deploy-${hostName}.json";
    config = {
      machine = hostName;
      acceptedKeys = keyTable acceptedKeys;
      zoneMachines = lib.mapAttrs (_machine: keyTable) zoneMachines;
      inherit (cfg)
        integrityKeys
        substituters
        lockPath
        lockWaitSec
        gcRootsDir
        generationsKept
        unprivilegedUser
        unprivilegedHome
        ;
    };
  };
in
{
  options.clan-destiny.ci.deploy-agent = {
    enable = lib.mkOption {
      description = ''
        Install the deploy agent and the forced-command keys that reach it.
        The default is true on each machine that the clan builds and that has
        a zone cache. A machine without the agent cannot be deployed to.
      '';
      type = lib.types.bool;
      default = ownership.isDeployable hostName;
      defaultText = lib.literalMD "whether the ownership table makes this machine deployable";
    };

    package = lib.mkOption {
      description = ''
        The clan-destiny-deploy-agent package, built with the nix of this
        machine. As root, `nix store verify` and `nix-env` open the local
        store directly, so they must be the version of the daemon.
      '';
      type = lib.types.package;
      default = destiny-core'.deploy-agent.override { nix = config.nix.package; };
      defaultText = lib.literalMD "the deploy-agent package from destiny-core, over `config.nix.package`";
    };

    integrityKeys = lib.mkOption {
      description = ''
        The public keys, as `<name>:<body>`, that can show that the bytes of a
        path are intact, but never authorize a policy. Most paths of a closure
        are substituted and carry only the signature of the upstream cache. A
        path that the fleet built carries the signature of the first policy
        that copied it to the zone cache.

        Do not merge these keys with the accepted keys. A key that signed a
        substitute would then authorize an activation.
      '';
      type = with lib.types; listOf nonEmptyStr;
      default = [ upstreamCacheKey ] ++ ownership.integrityTrustedPublicKeys;
      defaultText = lib.literalMD "the upstream cache's key and every live or retired policy key";
    };

    substituters = lib.mkOption {
      description = ''
        The caches where the closure check looks for a signature that the
        local copy does not have. Without one, the check refuses a path that
        this machine built before its first deployment. The check reads its
        substituters from this list only, not from `nix.conf`. The default is
        the zone cache of this machine, except on the cache host itself.
      '';
      type = with lib.types; listOf nonEmptyStr;
      default = lib.optional (zoneCacheUrl != null && !servesItself) zoneCacheUrl;
      defaultText = lib.literalMD "the zone cache of this machine, unless it is that cache";
    };

    lockPath = lib.mkOption {
      description = ''
        The file that the agent locks during an activation, so that two
        connections cannot change one system profile at the same time. Root
        creates it when necessary.
      '';
      type = lib.types.path;
      default = "/run/clan-destiny-deploy.lock";
    };

    lockWaitSec = lib.mkOption {
      description = ''
        How long a deployment waits for another deployment on this machine,
        in seconds, before the agent refuses it. The agent reports the wait
        every 30 seconds.
      '';
      type = lib.types.ints.unsigned;
      default = 600;
    };

    gcRootsDir = lib.mkOption {
      description = ''
        The directory where a cache host pins the closures that it serves. A
        copied closure has no root, so without this directory the next
        collection deletes it from the cache.
      '';
      type = lib.types.path;
      default = "/nix/var/nix/gcroots/clan-destiny";
    };

    generationsKept = lib.mkOption {
      description = ''
        How many closures of one machine a cache host keeps pinned. The
        target keeps its own closures, so a root only has to last until the
        target fetched the closure. Two covers a deployment that is still in
        progress when the next closure arrives.
      '';
      type = lib.types.ints.between 2 64;
      default = 3;
    };

    unprivilegedUser = lib.mkOption {
      description = ''
        The account of the realise step. As an untrusted client, it cannot
        disable the signature check of the daemon or add a trusted key.
      '';
      type = lib.types.nonEmptyStr;
      default = "clan-destiny-deploy";
    };

    unprivilegedHome = lib.mkOption {
      description = ''
        The home of the unprivileged account, mode 0700. nix writes its
        caches there and fails when it cannot. It holds only data that nix can
        fetch again.
      '';
      type = lib.types.path;
      default = "/var/cache/clan-destiny-deploy";
    };

  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = isReceiver -> cfg.enable;
          message = ''
            clan-destiny.ci.deploy-agent: ${hostName} is a zone cache, and the
            agent is what pins the closures it caches. Without it every copied
            closure is unrooted and the next collection under disk pressure
            takes it.
          '';
        }
      ];

      lib.clan-destiny.ci.deploy-agent = {
        inherit publicKeyOf;

        # The ed25519 keypair generator of the module that holds the private
        # half.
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

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = acceptedKeys != [ ];
          message = ''
            clan-destiny.ci.deploy-agent: ${hostName} accepts no signing policy,
            so nothing could ever be deployed to it. Give it an owner, or an
            `acceptedSigningPolicies` list, in the ownership instance.
          '';
        }
        {
          assertion = servesItself || cfg.substituters != [ ];
          message = ''
            clan-destiny.ci.deploy-agent: ${hostName} names no cache for the
            closure check. A path this machine built before it was ever
            deployed to would then be refused rather than vouched for. Set
            `clan-destiny.ci.harmonia.urlByReceiver` for ${toString receiver}, or
            name a cache in `clan-destiny.ci.deploy-agent.substituters`.
          '';
        }
      ];

      environment.systemPackages = [ cfg.package ];

      # The daemon trusts the integrity keys. This lets the daemon store a
      # path. It does not authorize an activation: only the accepted keys of
      # the agent do.
      nix.settings.trusted-public-keys = cfg.integrityKeys;

      nix.settings.substituters = lib.optional (zoneCacheUrl != null && !servesItself) zoneCacheUrl;
      nix.settings.trusted-substituters = lib.optional (
        zoneCacheUrl != null && !servesItself
      ) zoneCacheUrl;

      users = with usergroups.users.${cfg.unprivilegedUser}; {
        groups.${cfg.unprivilegedUser}.gid = lib.mkForce gid;
        users.${cfg.unprivilegedUser} = {
          uid = lib.mkForce uid;
          group = cfg.unprivilegedUser;
          home = cfg.unprivilegedHome;
          # The tmpfiles rule below creates the home. `createHome` would also
          # set the owner and mode at each boot.
          createHome = false;
          isSystemUser = true;
        };
        users.root.openssh.authorizedKeys.keys = [
          (authorizedKeyLine {
            operations = [
              "ping"
              "deploy"
            ];
            publicKey = publicKeyOf deployActivateKey;
          })
        ]
        ++ lib.optional isReceiver (authorizedKeyLine {
          operations = [
            "ping"
            "register-root"
          ];
          publicKey = publicKeyOf deployRegisterRootKey;
        });
      };

      # An allowed user, not a trusted user, so that the signature check
      # applies to the realise step.
      nix.settings.allowed-users = [ cfg.unprivilegedUser ];

      systemd.tmpfiles.rules = [
        "d ${cfg.unprivilegedHome} 0700 ${cfg.unprivilegedUser} ${cfg.unprivilegedUser} - -"
      ]
      ++ lib.optional isReceiver "d ${cfg.gcRootsDir} 0755 root root - -";
    })
  ];
}
