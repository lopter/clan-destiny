{
  description = "No Man's Lab";

  inputs = {
    catppuccin.url = "github:catppuccin/nix";
    catppuccin.inputs.nixpkgs.follows = "nixpkgs";

    clan-core.url = "git+https://git.clan.lol/clan/clan-core?ref=main&shallow=1";
    # clan-core.url = "git+file:///stash/home/kal/cu/src/nix/clan-core/main?ref=lo-mixed-systems";
    # clan-core.url = "git+file:///Users/kal/src/nix/clan-core/main?ref=lo-mixed-systems";
    clan-core.inputs.nixpkgs.follows = "nixpkgs";
    clan-core.inputs.nix-darwin.follows = "nix-darwin";
    clan-core.inputs.flake-parts.follows = "flake-parts";
    clan-core.inputs.treefmt-nix.follows = "destiny-core/treefmt-nix";

    destiny-core.url = "git+ssh://gitolite@gitolite.kalessin.fr/destiny-core?ref=wip";
    # destiny-core.url = "git+file:///Users/kal/projs/destiny-core/wip";
    # destiny-core.url = "git+file:///stash/home/kal/cu/projs/destiny-core/wip";

    destiny-config.url = "git+ssh://gitolite@gitolite.kalessin.fr/louis/destiny-config?ref=wip";
    # destiny-config.url = "git+file:///Users/kal/projs/destiny-config";
    # destiny-config.url = "git+file:///stash/home/kal/cu/projs/destiny-config";
    destiny-config.inputs.nixpkgs.follows = "nixpkgs";
    destiny-config.inputs.destiny-core.follows = "destiny-core";

    flake-parts.follows = "destiny-core/flake-parts";

    # home-manager.url = "git+file:///stash/home/kal/cu/src/nix/home-manager";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    lanzaboote.url = "github:nix-community/lanzaboote";
    lanzaboote.inputs.nixpkgs.follows = "nixpkgs";
    lanzaboote.inputs.crane.follows = "destiny-core/crane";

    llm-agents.url = "github:numtide/llm-agents.nix";
    llm-agents.inputs.flake-parts.follows = "flake-parts";
    llm-agents.inputs.nixpkgs.follows = "nixpkgs";
    llm-agents.inputs.treefmt-nix.follows = "destiny-core/treefmt-nix";

    nix2container.follows = "destiny-core/nix2container";
    nix2container.inputs.nixpkgs.follows = "nixpkgs";

    nix-auth.url = "github:numtide/nix-auth";
    nix-auth.inputs.nixpkgs.follows = "nixpkgs";
    nix-auth.inputs.flake-parts.follows = "flake-parts";
    nix-auth.inputs.treefmt-nix.follows = "destiny-core/treefmt-nix";

    nixpkgs.follows = "destiny-core/nixpkgs";
    # nixpkgs.url = "git+file:///Users/kal/src/nix/nixpkgs/nixos-unstable-lo-patches";

    nixpkgs-mindforger.url = "git+https://github.com/lopter/nixpkgs?ref=lo-mindforger&shallow=1";

    nixos-apple-silicon.url = "github:nix-community/nixos-apple-silicon?rev=3902c801519264191a7c3dfec8dd1f9faeb38fd5"; # linux 7.0
    nixos-apple-silicon.inputs.nixpkgs.follows = "nixpkgs";

    nixos-hardware.url = "github:NixOS/nixos-hardware";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    nixos-t2-iso.url = "github:t2linux/nixos-t2-iso";
    nixos-t2-iso.inputs.nixpkgs.follows = "nixpkgs";
    nixos-t2-iso.inputs.nixos-hardware.follows = "nixos-hardware";

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs =
    inputs@{
      self,
      flake-parts,
      destiny-config,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { lib, withSystem, ... }:
      {
        systems = [
          "x86_64-linux"
          "aarch64-linux"
          "aarch64-darwin"
        ];
        imports = [
          inputs.clan-core.flakeModules.default

          ./library/bash/flake-module.nix

          ./library/esphome/flake-module.nix

          ./library/nix/flake-module.nix
          ./library/nix/nixosModules/flake-module.nix
          ./library/nix/nixosModules/postgresql/tests/flake-module.nix
          ./library/nix/packages/fly-io-pop/flake-module.nix
        ];
        # https://docs.clan.lol/getting-started/flake-parts/
        clan = {
          inherit self;

          meta.name = "ClanDestiny";

          # Make flake available in modules
          specialArgs.self = {
            inherit (self)
              darwinModules
              inputs
              lib
              nixosModules
              packages
              ;
          };
          inventory.instances = {
            sshd = {
              module = {
                name = "sshd";
                input = "clan-core";
              };
              roles.server.tags = [ "all" ];
              roles.client.tags = [ "all" ];
            };
            user-root = {
              module = {
                name = "users";
                input = "clan-core";
              };
              roles.default.tags = [ "all" ];
              roles.default.settings = {
                user = "root";
                prompt = false;
              };
            };
          };
          inventory.machines.genie.machineClass = "darwin";
          machines =
            let
              names = [
                "trifle-nebula"
                "lady-3jane"
                "nsrv-sfo-ashpool"
                "nsrv-sfo-jaguar"
                "nsrv-sfo-quark"
                "nsrv-cdg-jellicent"
                "nsrv-cfr-scylla"
                "rpi-cdg-hass"
                "nsrv-cfr2-mulogo"
                "straylight"
                "wks-sfo-wintermute"
              ];
              mkMachine =
                hostname:
                let
                  # We need to resolve those imports ahead of module evaluation,
                  # because using the config (via `config.networking.hostName`)
                  # while modules are being collected for evaluation will cause an
                  # infinite recursion:
                  hostConfigModules = builtins.filter builtins.pathExists [
                    (./machines + "/${hostname}/configuration.nix")
                    (./machines + "/${hostname}/disko.nix")
                    (./machines + "/${hostname}/hardware-configuration.nix")
                    ((builtins.toPath destiny-config) + "/machines/${hostname}/configuration.nix")
                  ];
                  privateConfigModules = lib.optionals (builtins.hasAttr "nixosModules" destiny-config) (
                    builtins.attrValues destiny-config.nixosModules
                  );
                in
                {
                  imports =
                    hostConfigModules
                    ++ privateConfigModules
                    ++ [
                      self.nixosModules.shared
                    ];
                  networking.hostName = hostname;
                };
            in
            lib.genAttrs names mkMachine
            // {
              genie = {
                imports =
                  let
                    hostConfigModules = builtins.filter builtins.pathExists [
                      ./machines/genie/configuration.nix
                      ((builtins.toPath destiny-config) + "/machines/genie/configuration.nix")
                    ];
                    privateConfigModules =
                      lib.optionals (builtins.hasAttr "darwinModules" destiny-config) (
                        builtins.attrValues destiny-config.darwinModules
                      );
                  in
                    hostConfigModules
                    ++ privateConfigModules;
                networking.hostName = "genie";
              };
            };
        };

        # Generate custom installers for us outside of the clan logic,
        # this is useful for rescue, and disaster recovery operations:
        flake.nixosConfigurations = withSystem "x86_64-linux" (
          { inputs', ... }:
          let
            emptyModule = { };
            attrPath = [
              "nixosModules"
              "knownSshKeys"
            ];
            maybeKnownSshKeysModule = lib.attrByPath attrPath emptyModule destiny-config;
            installerModule =
              {
                config,
                inputs,
                lib,
                pkgs,
                ...
              }:
              let
                destiny-core' = inputs.destiny-core.packages.${pkgs.stdenv.hostPlatform.system};
                rootSshAuthorizedKeys = config.users.users.root.openssh.authorizedKeys.keys;
              in
              {
                environment.systemPackages = with pkgs; [
                  gnupg
                  pinentry-curses
                  pass

                  destiny-core'.chroot-enter
                  destiny-core'.mount-mnt
                ];
                services.tailscale.enable = true;
                systemd.services.sshd.wantedBy = pkgs.lib.mkForce [ "multi-user.target" ];
                time.timeZone = "UTC";
                warnings = lib.optional (builtins.length rootSshAuthorizedKeys == 0) (
                  "No SSH key was configured for `root`, please set one "
                  + "if you want to remotely access the installer."
                );
              };
            specialArgs = {
              inherit
                inputs
                inputs'
                self
                lib
                ;
            };
            baseModules = [
              installerModule
              maybeKnownSshKeysModule

              self.nixosModules.base-pkgs
              self.nixosModules.linux
              self.nixosModules.nix-settings
              self.nixosModules.ssh
              self.nixosModules.typed-tags
            ];
            mkInstaller =
              cdModule:
              { system, extraModules }:
              lib.nixosSystem {
                inherit specialArgs system;
                modules = [ cdModule ] ++ baseModules ++ extraModules;
              };
            mkNixosInstaller = mkInstaller "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix";
            mkAsahiNixosInstaller = mkInstaller inputs.nixos-apple-silicon.nixosModules.apple-silicon-installer;
          in
          {
            nixos-installer-x86_64-linux = mkNixosInstaller {
              system = "x86_64-linux";
              extraModules = [ { networking.hostName = "clan-destiny-rescue"; } ];
            };
            # Installer for the clan-test QEMU VM: same base as the rescue ISO
            # but with a serial console on ttyS0 (the VM wires ttyS0 to a UNIX
            # socket reachable via `console-clan-test`), so the installer is
            # operable — and the install can run — without depending on the VM's
            # network. ttyS0 is last so it is the primary console (kernel +
            # auto-login getty). Kept separate so the rescue ISO is unaffected.
            nixos-installer-clan-test-x86_64-linux = mkNixosInstaller {
              system = "x86_64-linux";
              extraModules = [
                { networking.hostName = "clan-test-installer"; }
                { boot.kernelParams = [ "console=tty0" "console=ttyS0,115200" ]; }
              ];
            };
            nixos-installer-t2-x86_64-linux = mkNixosInstaller {
              system = "x86_64-linux";
              extraModules = [
                { networking.hostName = "clan-destiny-rescue-t2"; }
                inputs.nixos-hardware.nixosModules.apple-t2
                {
                  hardware.apple-t2.firmware.enable = true;
                  nixpkgs.config.allowUnfreePredicate =
                    pkg: builtins.elem (lib.getName pkg) [ "brcm-firmware" "brcm-firmware-sonoma-zstd" ];
                }
              ];
            };
            nixos-installer-asahi-aarch64-linux = mkAsahiNixosInstaller {
              system = "aarch64-linux";
              extraModules = [
                {
                  boot.supportedFilesystems.zfs = lib.mkForce true;
                  hardware.asahi.enable = true;
                  hardware.asahi.pkgsSystem = "x86_64-linux";
                  # hardware.asahi.peripheralFirmwareDirectory = ./.;
                  networking.hostName = "clan-destiny-rescue-asahi";
                  networking.modemmanager.enable = false;
                  nixpkgs.hostPlatform = "aarch64-linux";
                  nixpkgs.buildPlatform = "x86_64-linux";
                  # NetworkManager is built with `-Dmodem_manager=true` and
                  # keeps `modemmanager` in its closure regardless of the
                  # `networking.modemmanager.enable` option (which only governs
                  # the service). ModemManager fails to cross-compile from
                  # x86_64 (its gdbus-codegen object-manager glue is not emitted
                  # under cross), and a rescue ISO does not need WWAN support, so
                  # rebuild NetworkManager without it to drop it from the graph.
                  nixpkgs.overlays = [
                    (final: prev: {
                      networkmanager = prev.networkmanager.overrideAttrs (old: {
                        buildInputs = builtins.filter (
                          p: (p.pname or "") != "modemmanager"
                        ) old.buildInputs;
                        mesonFlags =
                          builtins.filter (
                            f: f != (final.lib.mesonBool "modem_manager" true)
                          ) old.mesonFlags
                          ++ [ (final.lib.mesonBool "modem_manager" false) ];
                      });
                    })
                  ];
                }
              ];
            };
          }
        );

        perSystem =
          { pkgs, inputs', self', ... }:
          {
            packages.nginxWithPamSupport =
            let
              modulesArgsOverride = nginxMainline: nginxMainline.override(prev: {
                modules = with pkgs.nginxModules; [ brotli dav moreheaders pam ];
              });
              setBuildFlagsAttrsOverride = nginxMainline: nginxMainline.overrideAttrs(prev: {
                CFLAGS = lib.concatStringsSep " " [
                  "-O3"
                  "-pipe"
                  "-fno-plt"
                  "-fexceptions"
                  "-Wp,-D_FORTIFY_SOURCE=3"
                  "-Wall"
                  "-Wextra"
                  "-Wstrict-prototypes"
                  "-Werror=format-security"
                  "-fstack-clash-protection"
                  "-fcf-protection"
                  "-fno-omit-frame-pointer"
                  "-mno-omit-leaf-frame-pointer"
                ];
              });
            in
              lib.pipe pkgs.nginxMainline [
                modulesArgsOverride
                setBuildFlagsAttrsOverride
              ];

            packages.toolbelt = pkgs.symlinkJoin {
              name = "clan-destiny";
              paths = [ inputs'.destiny-core.packages.toolbelt ];
              nativeBuildInputs = [ pkgs.makeWrapper ];
              postBuild = ''
                wrapProgram $out/bin/clan-destiny \
                  --prefix PATH : ${lib.makeBinPath [ inputs'.clan-core.packages.clan-cli ]} \
                  --set DESTINY_CONFIG_OUT ${inputs'.destiny-config.packages.config}
              '';
            };

            devShells =
            let
              mkShell = attrs: pkgs.mkShell (attrs // {
                packages = (attrs.packages or [])
                  ++ (with inputs'.clan-core.packages; [
                  clan-cli
                  ])
                  ++ (with inputs'.destiny-core.packages; [
                    git-fetch-and-checkout
                    toolbelt
                    n
                  ]);
                shellHook = ''
                  export SOPS_PGP_FP=587982779FC79ED146018F8C4E65D33603D146A6
                '';

              });
            in
            {
              default = mkShell {
                packages = with pkgs; [
                  fd
                  entr

                  (writeShellApplication {
                    name = "watchloop-build-host";
                    text = ''
                      [ -n "$1" ] || {
                        printf "Usage: %s hostname\n" "$0"
                        exit 1;
                      }
                      printf "→ Press space to start a build manually and q to exit\n"
                      fd '.+\.(nix|py)$' | entr -p nix build --show-trace ".#nixosConfigurations.$1.config.system.build.toplevel" "$@"
                    '';
                  })

                  (writeShellScriptBin "build-live-cd" ''
                    ${lib.getExe nix} build .#nixosConfigurations.nixos-installer-x86_64-linux.config.system.build.isoImage "$@"
                  '')
                ];
              };

              fly-io-pop = mkShell {
                packages = (with pkgs; [
                  age
                  sops
                  ssh-to-age
                  flyctl
                  skopeo
                ])
                ++ (with self'.packages; [
                  fly-pop-cli
                  pop-console
                  pop-deploy
                  pop-releases
                  pop-sops
                  pop-ssh
                ]);
              };
            };
          };
      }
    );
}
