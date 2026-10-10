# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Distributed remote-builder service: role `server` accepts Nix builds from
# every machine holding role `client` in the same instance. The builder's
# capabilities (systems, features, parallelism) are declared once, on the
# server's inventory settings, and every client derives its
# `nix.buildMachines` entry from them.
{ lib, ... }:
let
  userName = "nix-builder";

  # One shared ed25519 keypair per (client, server) pair. `share = true` plus
  # the pair baked into the generator name lets both ends declare the same
  # generator: the client consumes the private key at runtime, the server
  # reads the public key at eval time. The naming scheme matches the previous
  # standalone module so already-generated vars keep working unchanged.
  mkGeneratorName = client: server: "clan-destiny-remote-builder-${client}-${server}";
  mkVarGenerator = pkgs: {
    files = {
      publicKey.secret = false;
      privateKey = { };
    };
    runtimeInputs = [ pkgs.openssh ];
    script = ''
      ssh-keygen -t ed25519 -N "" -C "" -f $out/key
      mv $out/key $out/privateKey
      mv $out/key.pub $out/publicKey
    '';
    share = true;
  };

  sshHostAlias = server: "clan-destiny-remote-builder-${server}";
in
{
  _class = "clan.service";
  manifest.name = "clan-destiny/remote-builder";
  manifest.description = "Run Nix builds on machines in your network";
  manifest.readme = builtins.readFile ./README.md;
  manifest.categories = [ "Utility" ];

  roles.server = {
    description = ''
      A machine that accepts Nix builds from the client machines of the
      instance. Only NixOS servers are supported (the role emits no
      darwinModule); darwin machines can only be clients.
    '';
    interface =
      { lib, ... }:
      {
        options = {
          systems = lib.mkOption {
            description = ''
              Nix system types this builder can build for; fills
              `nix.buildMachines.*.systems` on every client of the instance.
            '';
            type = with lib.types; listOf nonEmptyStr;
          };
          supportedFeatures = lib.mkOption {
            description = ''
              Values for `nix.buildMachines.*.supportedFeatures` on every
              client of the instance.
            '';
            type = with lib.types; listOf nonEmptyStr;
            default = [ ];
          };
          maxJobs = lib.mkOption {
            description = ''
              Value for `nix.buildMachines.*.maxJobs` on every client of the
              instance.
            '';
            type = lib.types.int;
            default = 1;
          };
          sshHostname = lib.mkOption {
            description = ''
              Hostname clients dial to reach this builder. When null, clients
              fall back to this machine's `endPoint` in
              `clan-destiny.typed-tags.knownHosts`, and to the bare machine
              name as a last resort.
            '';
            type = with lib.types; nullOr nonEmptyStr;
            default = null;
          };
        };
      };

    perInstance =
      { machine, roles, ... }:
      {
        nixosModule =
          {
            config,
            lib,
            pkgs,
            self,
            ...
          }:
          let
            inherit (self.inputs.destiny-config.lib) usergroups;
            clients = lib.attrNames (roles.client.machines or { });
            generatorName = client: mkGeneratorName client machine.name;
          in
          {
            clan.core.vars.generators = lib.listToAttrs (
              map (client: lib.nameValuePair (generatorName client) (mkVarGenerator pkgs)) clients
            );

            nix.settings.trusted-users = [ userName ];

            users = with usergroups.users.${userName}; {
              groups.${userName}.gid = gid;
              users.${userName} = {
                uid = uid;
                group = userName;
                isSystemUser = true;
                createHome = true;
                homeMode = "0500";
                openssh.authorizedKeys.keys = map (
                  client: config.clan.core.vars.generators.${generatorName client}.files.publicKey.value
                ) clients;
                shell = pkgs.bash;
              };
            };
          };
      };
  };

  roles.client = {
    description = ''
      A machine that offloads Nix builds to the server machines of the
      instance. Works for both NixOS and darwin machines.
    '';
    interface =
      { lib, ... }:
      {
        options = {
          overrides = lib.mkOption {
            description = ''
              Per-server, client-local overrides of the capabilities a builder
              advertises, keyed by server machine name. Each field left null
              inherits the server's advertised value; a non-null field replaces
              it in this client's `nix.buildMachines` entry only.

              Use this when a client should treat a builder as less capable than
              it declares. For example, a native `aarch64-linux` client would
              rather build `aarch64-linux` locally than offload it to a builder
              that only emulates it via binfmt, so it overrides that builder's
              `systems` down to `[ "x86_64-linux" ]`.
            '';
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  systems = lib.mkOption {
                    description = "Overrides the builder's advertised `systems`.";
                    type = with lib.types; nullOr (listOf nonEmptyStr);
                    default = null;
                  };
                  supportedFeatures = lib.mkOption {
                    description = "Overrides the builder's advertised `supportedFeatures`.";
                    type = with lib.types; nullOr (listOf nonEmptyStr);
                    default = null;
                  };
                  maxJobs = lib.mkOption {
                    description = "Overrides the builder's advertised `maxJobs`.";
                    type = with lib.types; nullOr int;
                    default = null;
                  };
                };
              }
            );
            default = { };
          };
        };
      };
    perInstance =
      { machine, roles, ... }:
      let
        clientModule =
          {
            config,
            lib,
            pkgs,
            ...
          }:
          let
            servers = roles.server.machines or { };
            clientOverrides = roles.client.machines.${machine.name}.settings.overrides;
            generatorName = server: mkGeneratorName machine.name server;
            dialHostname =
              server: settings:
              let
                endPoint = (config.clan-destiny.typed-tags.knownHosts.${server} or { }).endPoint or null;
              in
              if settings.sshHostname != null then
                settings.sshHostname
              else if endPoint != null then
                endPoint
              else
                server;
            mkMatchBlock = server: serverCfg: ''
              Host ${sshHostAlias server}
                User ${userName}
                Hostname ${dialHostname server serverCfg.settings}
                BatchMode yes
                IdentityFile ${config.clan.core.vars.generators.${generatorName server}.files.privateKey.path}
            '';
          in
          {
            clan.core.vars.generators = lib.mapAttrs' (
              server: _serverCfg: lib.nameValuePair (generatorName server) (mkVarGenerator pkgs)
            ) servers;

            nix.distributedBuilds = true;
            nix.buildMachines = lib.flip lib.mapAttrsToList servers (
              server: serverCfg:
              let
                override = clientOverrides.${server} or { };
                # A null override field inherits the server's advertised value.
                resolve = field:
                  if (override.${field} or null) != null then
                    override.${field}
                  else
                    serverCfg.settings.${field};
              in
              {
                systems = resolve "systems";
                supportedFeatures = resolve "supportedFeatures";
                maxJobs = resolve "maxJobs";
                protocol = "ssh-ng";
                hostName = sshHostAlias server;
              }
            );

            programs.ssh.extraConfig = builtins.concatStringsSep "\n" (
              lib.mapAttrsToList mkMatchBlock servers
            );
          };
      in
      {
        nixosModule = clientModule;
        darwinModule = clientModule;
      };
  };
}
