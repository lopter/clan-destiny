# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  inherit (self.inputs)
    destiny-core
    destiny-config
    llm-agents
    ;
  inherit (destiny-core.lib) attrsToEnvironmentString;
  inherit (config.lib.clan-destiny) ports usergroups;
  inherit (pkgs.stdenv.hostPlatform) isDarwin system;
  inherit (config.networking) hostName;

  user = "kal";
  userAuthorizedSSHKey = config.clan-destiny.typed-tags.knownSshKeys.louisGPGAuthKey;

  locale = "en_US.UTF-8";
  environ = {
    inherit locale;
    LANG = locale;
    LANGUAGE = locale;
    LC_CTYPE = locale;
    LC_NUMERIC = locale;
    LC_TIME = locale;
    LC_COLLATE = locale;
    LC_MONETARY = locale;
    LC_MESSAGES = locale;
    LC_PAPER = locale;
    LC_NAME = locale;
    LC_ADDRESS = locale;
    LC_TELEPHONE = locale;
    LC_MEASUREMENT = locale;
    LC_IDENTIFICATION = locale;

    EMAIL = "louis@opter.org";
    MANWIDTH = "80";
    MY_TMP = "/tmp/${user}/tmp";
    MY_BUILD = "/tmp/${user}/build";
    PAGER = "less -FRX";
    PASSWORD_STORE_X_SELECTION = "primary";
    PGTZ = "UTC";
    REPLYTO = "louis@opter.org";
    SHARED_CLAUDE_TMP = "/tmp/${user}/claude";
    WINEDEBUG = "-all";
  };
in
{
  clan-destiny = {
    nixpkgs.unfreePredicates = [
      "castlabs-electron"
      "claude-code"
      "claude-desktop"
      "discord"
      "telegram-desktop"
      "vault"
      "widevine-cdm"
    ];
    syncthing.createUserAccounts = [ user ];
  };

  home-manager.users."${user}" =
  let
    nixpkgsCfg = config.nixpkgs.config;
    syncthingVars = config.clan.core.vars.generators."clan-destiny-syncthing-account-${user}";
    syncthingCert = syncthingVars.files.cert.path;
    syncthingKey = syncthingVars.files.key.path;
  in
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      options.clan-destiny.fixedWidthFontSize = lib.mkOption {
        description = "Configure the Monospace font size";
        type = lib.types.int;
        default = 13;
      };

      config = {
        nixpkgs.overlays = import (destiny-core + "/third_party/overlays.nix");

        catppuccin.enable = true;
        catppuccin.flavor = "latte";
        catppuccin.nvim.enable = false;
        # Disable catppuccin for firefox because it would require managing all
        # extensions configurationn from home-manager, and I am not ready for
        # that. This causes some evaluation warning that can safely be ignored.
        # See also: https://github.com/catppuccin/nix/issues/602
        catppuccin.firefox.profiles."s2nt6rj0.main".enable = false;
        catppuccin.firefox.profiles.default.enable = false;

        home.homeDirectory =
          if isDarwin
          then "/Users/${user}"
          else "/stash/home/${user}/cu";

        home.packages =
          with pkgs;
          [
            anki
            aspell
            aspellDicts.en
            aspellDicts.fr
            basedpyright
            bash-language-server
            binutils
            devenv
            direnv
            entr
            # discord
            ffmpeg
            # fzf
            gh
            git-spice
            gv # replace with nix-visualize
            httpie
            hunspell
            hunspellDicts.en-us
            hunspellDicts.fr-any
            ipcalc
            lazygit
            man-pages
            man-pages-posix
            minicom
            # Until @teto merges the correct stuff:
            # See https://discourse.nixos.org/t/plugins-for-neovim-are-not-installed-for-neovim-qt/29712/10
            neovide
            (neovim-qt.override { neovim = config.programs.neovim.finalPackage; })
            # nil
            nixd
            nix-output-monitor
            nix-prefetch-github
            nix-tree
            pngcrush
            protols
            pv
            pwgen
            (python3.withPackages (
              ps: with ps; [
                click
                ipython
                requests
                pyyaml
              ]
            ))
            qalculate-qt
            shellcheck
            telegram-desktop
            tig
            tldr
            tofu-ls
            tree-sitter # apparently vim needs it on PATH
            typescript-language-server
            vscode-extensions.vadimcn.vscode-lldb
            vscode-langservers-extracted
            xkcdpass
            yt-dlp

            self.packages.${system}.toolbelt
          ]
          ++ (with destiny-core.packages.${system}; [
            scp-untrusted
            ssh-untrusted
          ])
          ++ (with llm-agents.packages.${system}; [
            ccusage
            claude-code
            codex
          ]);

        nixpkgs.config = nixpkgsCfg;

        programs.btop = {
          enable = true;
          settings = {
            cpu_single_graph = true;
            show_disks = false; # See: https://github.com/aristocratos/btop/pull/869
          };
        };

        programs.direnv = {
          enable = true;
          nix-direnv.enable = true;
        };

        programs.bash = {
          enable = true;
          sessionVariables = environ;
          enableVteIntegration = true;
          bashrcExtra = # bash
            ''
              . ${pkgs.bash-preexec}/share/bash/bash-preexec.sh

              HISTCONTROL="ignorespace"
              HISTFILE="$HOME/.histfile"
              HISTSIZE=1000
              HISTFILESIZE=10000
              HIST_ARCHIVE_DIR="$HOME/archives/bash"
              HIST_HOSTNAME="$(hostname -s)"
              _archive_history() {
                  local histline="$1"

                  local year_month="$(date "+%Y-%m")"
                  local cur_dir="$HIST_ARCHIVE_DIR/$year_month"
                  mkdir -p "$cur_dir"

                  if [ $(echo -n "$histline" | ${lib.getExe pkgs.gnugrep} -c "^[[:space:]]*$") -eq 0 ]; then
                      local cur_time=$(date "+%H:%M:%S%z")
                      local cur_file="$year_month-$(date "+%d")_''${USER}_$HIST_HOSTNAME.log"
                      echo "$cur_time $histline" >> "$cur_dir/$cur_file"
                  fi
              }
              preexec_functions+=(_archive_history)
            '';
        };

        programs.fzf = {
          enable = true;
          defaultCommand = "rg --files --follow 2>&-";
          enableZshIntegration = true;
          enableBashIntegration = true;
        };

        programs.firefox = {
          enable = true;
          languagePacks = [ "fr" "en-US" ];
          profiles =
            let
              mkContainer =
                attrs:
                {

                }
                // attrs;
            in
            {
              "s2nt6rj0.main" = {
                id = 0;
                isDefault = true;
                containers.banking = mkContainer {
                  id = 1;
                  icon = "dollar";
                  color = "green";
                };
                containers.main = mkContainer {
                  id = 2;
                  icon = "circle";
                  color = "blue";
                };
                containers.personal = mkContainer {
                  id = 4;
                  icon = "fingerprint";
                  color = "purple";
                };
                containers.social = mkContainer {
                  id = 3;
                  icon = "briefcase";
                  color = "pink";
                };
                containersForce = true;
                search.default = "Kagi";
                search.engines = # {{{
                let
                  searchMusicBrainz = { type, alias }: {
                    urls = [
                      {
                        template = "https://musicbrainz.org/search";
                        params = [
                          (lib.nameValuePair "type" type)
                          (lib.nameValuePair "method" "indexed")
                          (lib.nameValuePair "query" "{searchTerms}")
                        ];
                      }
                    ];
                    definedAliases = [ alias ];
                  };
                  repologyIcon = builtins.fetchurl {
                    url = "https://raw.githubusercontent.com/repology/repology-logo/master/repology-logo.svg";
                    sha256 = "1e4V7fju01ZsDYAgXF8pQbWtjjxuMXfCCQmzA/LUhAk=";
                  };
                in
                {
                  Amazon = {
                    urls = [ { template = "https://www.amazon.com/s?k={searchTerms}"; } ];
                    definedAliases = [ "az" ];
                    icon = "https://www.amazon.com/favicon.ico";
                  };
                  "Amazon FR" = {
                    urls = [ { template = "https://www.amazon.fr/s?k={searchTerms}"; } ];
                    definedAliases = [ "azf" ];
                    icon = "https://www.amazon.fr/favicon.ico";
                  };
                  "Apple Developer" = {
                    urls = [ { template = "https://developer.apple.com/search/?q={searchTerms}&type=documentation"; } ];
                    definedAliases = [ "ad" ];
                    icon = "https://developer.apple.com/favicon.ico";
                  };
                  "Arch Linux" = {
                    urls = [ { template = "https://wiki.archlinux.org/index.php?search={searchTerms}"; } ];
                    definedAliases = [ "aw" ];
                  };
                  "Bandcamp" = {
                    urls = [ { template = "https://bandcamp.com/search?q={searchTerms}"; } ];
                    definedAliases = [ "bc" ];
                    icon = "https://s4.bcbits.com/img/favicon/favicon-32x32.png";
                  };
                  "Bazel Build" = {
                    urls = [ { template = "https://bazel.build/s/results?q={searchTerms}"; } ];
                    definedAliases = [ "bb" ];
                    icon = "https://registry.bazel.build/favicon.png";
                  };
                  "Bazel Central Registry" = {
                    urls = [ { template = "https://registry.bazel.build/search?q={searchTerms}"; } ];
                    definedAliases = [ "bcr" ];
                    icon = "https://registry.bazel.build/favicon.png";
                  };
                  "Click" = {
                    urls = [ { template = "https://click.palletsprojects.com/en/latest/search/?q={searchTerms}"; } ];
                    definedAliases = [
                      "click"
                      "pc"
                    ];
                    icon = "https://click.palletsprojects.com/en/latest/_static/click-icon.png";
                  };
                  "CTAN" = {
                    urls = [ { template = "https://ctan.org/search?phrase={searchTerms}"; } ];
                    definedAliases = [ "ctan" ];
                    icon = "http://www.ctan.org/images/favicon.ico";
                  };
                  "ddg" = { # evaluation warning: Search engines are now referenced by id instead of by name, use 'ddg' instead of 'DuckDuckGo'
                    urls = [ { template = "https://duckduckgo.com/?q={searchTerms}"; } ];
                    definedAliases = [ "ddg" ];
                    icon = "https://duckduckgo.com/favicon.ico";
                  };
                  "FreeCAD Wiki" = {
                    urls = [ { template = "https://wiki.freecad.org/index.php?search={searchTerms}"; } ];
                    definedAliases = [ "fw" ];
                    icon = "https://wiki.freecad.org/images/FreeCAD-logo.svg";
                  };
                  "Debian Packages" = {
                    urls = [ { template = "https://packages.debian.org/search?keywords={searchTerms}"; } ];
                    definedAliases = [ "dpkg" ];
                    icon = "https://packages.debian.org/favicon.ico";
                  };
                  Discogs = {
                    urls = [ { template = "https://www.discogs.com/search?q={searchTerms}&type=all"; } ];
                    definedAliases = [ "discogs" ];
                  };
                  Emojipedia = {
                    urls = [ { template = "https://emojipedia.org/search?q={searchTerms}"; } ];
                    definedAliases = [ "emoji" ];
                  };
                  FedEx = {
                    urls = [ { template = "https://www.fedex.com/fedextrack/?trknbr={searchTerms}"; } ];
                    icon = "https://www.fedex.com/images/c/s1/fx-favicon.ico";
                    definedAliases = [ "fedex" ];
                  };
                  "google" = { # evaluation warning: Search engines are now referenced by id instead of by name, use 'google' instead of 'Google'
                    urls = [ { template = "https://www.google.com/search?q={searchTerms}"; } ];
                    definedAliases = [ "g" ];
                    icon = "https://www.gstatic.com/images/branding/searchlogo/ico/favicon.ico";
                  };
                  GitHub = {
                    urls = [ { template = "https://github.com/search?q={searchTerms}&type=repositories"; } ];
                    icon = "https://github.githubassets.com/favicons/favicon.svg";
                    definedAliases = [ "gh" ];
                  };
                  "Google Maps" = {
                    urls = [ { template = "https://maps.google.com/?q={searchTerms}"; } ];
                    icon = "https://www.google.com/images/branding/product/ico/maps15_bnuw3a_32dp.ico";
                    definedAliases = [ "maps" ];
                  };
                  "Go Packages" = {
                    urls = [ { template = "https://pkg.go.dev/search?q={searchTerms}"; } ];
                    icon = "https://pkg.go.dev/static/shared/icon/favicon.ico";
                    definedAliases = [ "gp" ];
                  };
                  "IETF" = {
                    urls = [ { template = "https://datatracker.ietf.org/doc/search?name={searchTerms}&sort=&rfcs=on&activedrafts=on&by=group&group="; } ];
                    icon = "https://static.ietf.org/dt/12.34.0/ietf/images/ietf-logo-nor-180.png";
                    definedAliases = [ "ietf" ];
                  };
                  "Kagi" = {
                    urls = [ { template = "https://kagi.com/search?q={searchTerms}"; } ];
                    definedAliases = [ "k" ];
                    icon = "https://search-cdn.kagi.com/v1/favicon-32x32.png";
                  };
                  "Kagi FR" = {
                    urls = [ { template = "https://kagi.com/search?q={searchTerms}&r=fr"; } ];
                    definedAliases = [ "kf" ];
                    icon = "https://search-cdn.kagi.com/v1/favicon-32x32.png";
                  };
                  "Kubernetes" = {
                    urls = [ { template = "https://kubernetes.io/search/?q={searchTerms}"; } ];
                    definedAliases = [ "k8s" ];
                    icon = "https://kubernetes.io/icons/icon-128x128.png";
                  };
                  "Home-assistant discourse" = {
                    urls = [ { template = "https://community.home-assistant.io/search?&q={searchTerms}"; } ];
                    definedAliases = [ "hd" ];
                    icon = "https://www.home-assistant.io/images/favicon-192x192.png";
                  };
                  "Home-Manager options" = {
                    urls = [ { template = "https://home-manager-options.extranix.com/?query={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "nh" ];
                  };
                  "Manpages" = {
                    urls = [ { template = "https://man.archlinux.org/search?q={searchTerms}&lang=en"; } ];
                    definedAliases = [ "man" ];
                  };
                  "MDN" = {
                    urls = [ { template = "https://developer.mozilla.org/en-US/search?q={searchTerms}"; } ];
                    icon = "https://developer.mozilla.org/favicon.svg";
                    definedAliases = [ "mdn" ];
                  };
                  "MusicBrainz Artists" = searchMusicBrainz { type = "artist"; alias = "mba"; };
                  "MusicBrainz Release (Album)" = searchMusicBrainz { type = "release"; alias = "mbr"; };
                  "NixOS Discourse" = {
                    urls = [ { template = "https://discourse.nixos.org/search?q={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "nd" ];
                  };
                  "NixOS options" = {
                    urls = [ { template = "https://search.nixos.org/options?query={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "no" ];
                  };
                  "Nix Packages" = {
                    urls = [
                      {
                        template = "https://search.nixos.org/packages";
                        params = [
                          (lib.nameValuePair "type" "packages")
                          (lib.nameValuePair "query" "{searchTerms}")
                        ];
                      }
                    ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "np" ];
                  };
                  "Nixpkgs PR tracker" = {
                    urls = [ { template = "https://ocfox.me/nixpkgs-tracker?pr={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "nt" ];
                  };
                  "NixOS Wiki" = {
                    urls = [ { template = "https://wiki.nixos.org/w/index.php?search={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "nw" ];
                  };
                  "Noogles" = {
                    urls = [ { template = "https://noogle.dev/q?term={searchTerms}"; } ];
                    icon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
                    definedAliases = [ "nf" ];
                  };
                  "NPM Package" = {
                    urls = [ { template = "https://www.npmjs.com/search?q={searchTerms}"; } ];
                    definedAliases = [ "npm" ];
                  };
                  "Python" = {
                    urls = [ { template = "https://docs.python.org/3/search.html?q={searchTerms}"; } ];
                    icon = "https://docs.python.org/3/_static/py.svg";
                    definedAliases = [ "py" ];
                  };
                  "PyPI" = {
                    urls = [ { template = "https://pypi.org/search/?q={searchTerms}"; } ];
                    icon = "https://docs.python.org/3/_static/py.svg";
                    definedAliases = [
                      "pp"
                      "pypi"
                    ];
                  };
                  "Repology (Projects)" = {
                    urls = [ { template = "https://repology.org/projects/?search={searchTerms}"; } ];
                    icon = repologyIcon;
                    definedAliases = [ "p" "pp" ];
                  };
                  "Repology (Maintainers)" = {
                    urls = [ { template = "https://repology.org/maintainers/?search={searchTerms}"; } ];
                    icon = repologyIcon;
                    definedAliases = [ "pm" ];
                  };
                  "RFC" = {
                    urls = [ { template = "https://datatracker.ietf.org/doc/html/rfc{searchTerms}"; } ];
                    icon = "https://static.ietf.org/dt/12.34.0/ietf/images/ietf-logo-nor-180.png";
                    definedAliases = [ "rfc" ];
                  };
                  "Rust docs" = {
                    urls = [ { template = "https://docs.rs/releases/search?query={searchTerms}"; } ];
                    icon = "https://www.rust-lang.org/static/images/favicon.svg";
                    definedAliases = [ "rd" ];
                  };
                  "Rust packages" = {
                    urls = [ { template = "https://crates.io/search?q={searchTerms}"; } ];
                    icon = "https://www.rust-lang.org/static/images/favicon.svg";
                    definedAliases = [ "rp" ];
                  };
                  "Rust stdlib" = {
                    urls = [ { template = "https://doc.rust-lang.org/std/index.html?search={searchTerms}"; } ];
                    icon = "https://www.rust-lang.org/static/images/favicon.svg";
                    definedAliases = [ "rs" ];
                  };
                  "Sphinx" = {
                    urls = [ { template = "https://www.sphinx-doc.org/en/master/search.html?q={searchTerms}"; } ];
                    icon = "	https://www.sphinx-doc.org/en/master/_static/favicon.svg";
                    definedAliases = [ "sphinx" ];
                  };
                  "Wikipedia FR" = {
                    urls = [ { template = "https://fr.wikipedia.org/w/index.php?search={searchTerms}"; } ];
                    icon = "https://fr.wikipedia.org/static/favicon/wikipedia.png";
                    definedAliases = [ "wf" ];
                  };
                  "Wikipedia EN" = {
                    urls = [ { template = "https://en.wikipedia.org/w/index.php?search={searchTerms}"; } ];
                    icon = "https://en.wikipedia.org/static/favicon/wikipedia.png";
                    definedAliases = [ "w" ];
                  };
                  "Wiktionary EN" = {
                    urls = [ { template = "https://en.wiktionary.org/w/index.php?search={searchTerms}"; } ];
                    definedAliases = [ "d" ];
                  };
                  "Wiktionary FR" = {
                    urls = [ { template = "https://fr.wiktionary.org/w/index.php?search={searchTerms}"; } ];
                    definedAliases = [ "df" ];
                  };
                  "WordReference EN → FR" = {
                    urls = [ { template = "https://www.wordreference.com/enfr/{searchTerms}"; } ];
                    icon = "https://www.wordreference.com/icon.svg";
                    definedAliases = [ "wef" ];
                  };
                  "WordReference FR → EN" = {
                    urls = [ { template = "https://www.wordreference.com/fren/{searchTerms}"; } ];
                    icon = "https://www.wordreference.com/icon.svg";
                    definedAliases = [ "wfe" ];
                  };
                  "youtube" = { # evaluation warning: Search engines are now referenced by id instead of by name, use 'youtube' instead of 'YouTube'
                    urls = [ { template = "https://www.youtube.com/results?search_query={searchTerms}"; } ];
                    icon = "https://www.youtube.com/img/favicon_144.png";
                    definedAliases = [ "yt" ];
                  };
                  "YouTube Music" = {
                    urls = [ { template = "https://music.youtube.com/search?q={searchTerms}"; } ];
                    icon = "https://music.youtube.com/img/favicon_144.png";
                    definedAliases = [ "ytm" ];
                  };
                }; # }}}
                search.force = true;
              };
            };
        };

        programs.gh.enable = true;

        programs.git = { # {{{
          enable = true;
          signing.format = null;
          ignores = [
            # directories
            "**/debug/"
            "**/.claude/"
            "**/.devenv/"
            "**/.direnv/"
            "**/*.egg-info/"
            "**/.mypy_cache/"
            "**/node_modules/"
            "**/__pycache__/"
            "**/target/"
            "**/.idea/"

            # files
            "**/AGENTS.md"
            "**/CLAUDE.md"
            "**/*.claude.md"
            "bazel-*"
            "result*"
            "Session.vim"
            ".ycm_extra_conf.py"
            ".devenv.flake.nix"
          ];
          # See: https://blog.gitbutler.com/how-git-core-devs-configure-git/

          settings = {
            user = {
              name = "Louis Opter";
              email = "louis@opter.org";
            };
            column.ui = "auto";
            branch.sort = "-committerdate";
            tag.sort = "version:refname";
            init.defaultBranch = "main";
            diff = {
              algorithm = "histogram";
              colorMoved = "plain";
              mnemonicPrefix = true;
              renames = true;
            };
            push = {
              default = "simple";
              autoSetupRemote = true;
              followTags = true;
            };
            fetch = {
              prune = true;
              pruneTags = true;
              all = false;
            };
            help.autocorrect = "prompt";
            commit.verbose = true;
            rerere = {
              enabled = true;
              autoupdate = true;
            };
            rebase = {
              autoStash = true;
              updateRefs = true;
            };
            merge.conflictstyle = "zdiff3";
          };
        }; # }}}

        programs.gpg = {
          enable = true;
          publicKeys = [
            {
              source = ../../../config/louis-pubkey.gpg;
              trust = "ultimate";
            }
          ];
        };

        # Let Home Manager install and manage itself:
        programs.home-manager.enable = true;
        programs.mpv = {
          enable = true;
          scriptOpts = {
            ytdl_hook.ytdl_path = "${pkgs.yt-dlp}/bin/yt-dlp";
          };
        };

        programs.neovim = # {{{
        let
          vim-desert256 = pkgs.vimUtils.buildVimPlugin {
            pname = "vim-desert256";
            version = "2010-10-17";
            src = pkgs.fetchFromGitHub {
              owner = "vim-scripts";
              repo = "desert256.vim";
              rev = "28218ba05f77003e720ede1e74efaa17cc3e9051";
              hash = "sha256-QDen762FPk+ODrzpLZbGBFZoolk7UFSPxkjzy0EvrcU=";
            };
          };
          vim-lucius = pkgs.vimUtils.buildVimPlugin {
            pname = "vim-lucius";
            version = "2020-06-18";
            src = pkgs.fetchFromGitHub {
              owner = "jonathanfilip";
              repo = "vim-lucius";
              rev = "b5dea9864ae64714da4635993ad2fc2703e7c832";
              hash = "sha256-FlSqTEQyYm17vR7sNw5hlq2Hpz1cWYr23ARsVNibUBM=";
            };
          };
          inlay-hint-nvim = pkgs.vimUtils.buildVimPlugin rec {
            pname = "inlay-hint.nvim";
            version = "1.2.0";
            src = pkgs.fetchFromGitHub {
              owner = "felpafel";
              repo = "inlay-hint.nvim";
              tag = "v${version}";
              hash = "sha256-bo3threhx3HWxaGUBV54iK0y5OXnbKsgHudoEtZUauE=";
            };
          };
          usePlugin = plugin: { type ? "lua", config }: { inherit plugin type config; };
          clipboardCmd = if isDarwin then "pbcopy" else "wl-copy";
        in
        {
          enable = true;
          defaultEditor = true;
          vimAlias = true;
          withPython3 = false;
          withRuby = false;
          plugins = with pkgs.vimPlugins; [
            (usePlugin fzf-lua {
              config = ''
                require('fzf-lua')
              '';
            })
            direnv-vim
            (usePlugin lsp-format-nvim { # {{{
              config = ''
                require("lsp-format").setup({})
              '';
            }) # }}}
            (usePlugin nvim-cmp { # {{{
              config = ''
                -- Autocompletion
                -- https://github.com/hrsh7th/nvim-cmp
                local cmp = require('cmp')

                cmp.setup({
                    sources = {
                        { name = 'nvim_lsp' }, -- Use LSP as a source for autocompletion
                    },
                    snippet = {
                        expand = function(args)
                            vim.snippet.expand(args.body)
                        end,
                    },
                    preselect = 'item', -- Automatically select the first item
                    completion = {
                        completeopt = 'menu,menuone,noinsert'
                    },
                    mapping = cmp.mapping.preset.insert({
                        ['<CR>'] = cmp.mapping.confirm({ select = true }), -- Confirm selection with Enter
                    }),
                })
              ''; # }}}
            })
            (usePlugin nvim-dap {
              config = ''
                local dap = require('dap')
                dap.adapters.codelldb = {
                  type = "executable",
                  command = "${pkgs.vscode-extensions.vadimcn.vscode-lldb}/share/vscode/extensions/vadimcn.vscode-lldb/adapter/codelldb",
                }
                dap.configurations.rust = {
                  {
                    name = "Cargo CodeLLDB (Launch)",
                    type = "codelldb",
                    request = "launch",
                    program = function()
                      return vim.fn.input('Path to executable: ', vim.fn.getcwd() .. '/', 'file')
                    end,
                    cwd = "''${workspaceFolder}",
                    stopOnEntry = false,
                  },
                }
              '';
            })
            (usePlugin nvim-dap-ui {
              config = ''
                local dapui = require("dapui")
                dapui.setup()
                dap.listeners.before.attach.dapui_config = function()
                  dapui.open()
                end
                dap.listeners.before.launch.dapui_config = function()
                  dapui.open()
                end
                dap.listeners.before.event_terminated.dapui_config = function()
                  dapui.close()
                end
                dap.listeners.before.event_exited.dapui_config = function()
                  dapui.close()
                end
              '';
            })
            cmp-nvim-lsp
            (usePlugin nvim-lspconfig { # {{{
              config = ''
                vim.lsp.enable({
                  'basedpyright',
                  'bashls',
                  -- 'clangd',
                  'cssls',
                  'gopls',
                  'html',
                  'jsonls',
                  'kotlin_language_server',
                  'nixd',
                  'protols',
                  'rust_analyzer',
                  'sourcekit',
                  'tofu_ls',
                  'ts_ls',
                })

                vim.lsp.config('clangd', {
                  settings = {
                    ['clangd'] = {
                      -- still loads for proto files for some reason…
                      filetypes = { 'c', 'cpp', 'objc', 'objcpp', 'cuda' },
                    },
                  },
                })

                vim.lsp.config('gopls', {
                  settings = {
                    ['gopls'] = {
                      hints = {
                        parameterNames = true,
                        functionTypeParameters = true,
                        assignVariableTypes = true,
                        rangeVariableTypes = true,
                        compositeLiteralFields = true,
                        compositeLiteralTypes = true,
                      }
                    },
                  },
                })
                vim.lsp.config('nixd', {
                  settings = {
                    ['nixd'] = {
                      nixpkgs = "import <nixpkgs> { }",
                    },
                  },
                })
                vim.lsp.config('rust-analyzer', {
                  settings = {
                    ['rust-analyzer'] = {
                      imports = {
                          granularity = {
                              group = "module",
                          },
                          prefix = "self",
                      },
                      cargo = {
                          buildScripts = {
                              enable = true,
                          },
                          features = "all",
                      },
                      completion = {
                          autoimport = {
                              enable = false,
                          },
                      },
                      procMacro = {
                          enable = true
                      },
                    },
                  },
                })
                vim.lsp.config('sourcekit', {
                  settings = {
                    ['sourcekit'] = {
                      filetypes = { "swift", "objc", "objcpp" },
                    },
                  },
                })
                vim.lsp.config('tofu_ls', {
                  settings = {
                    ['tofu_ls'] = {
                      filetypes = { 'opentofu', 'opentofu-vars', 'terraform', 'terraform-vars' },
                    },
                  },
                })

                vim.api.nvim_create_autocmd('LspAttach', {
                  callback = function(args)
                    local bufnr = args.buf ---@type number
                    local client = vim.lsp.get_client_by_id(args.data.client_id)
                    if client.supports_method('textDocument/inlayHint') then
                      vim.lsp.inlay_hint.enable(true, { bufnr = bufnr })
                      vim.keymap.set('n', '<leader>i', function()
                        vim.lsp.inlay_hint.enable(
                          not vim.lsp.inlay_hint.is_enabled({ bufnr = bufnr }),
                          { bufnr = bufnr }
                        )
                      end, { buffer = bufnr })
                    end
                    require("lsp-format").on_attach(client, bufnr)
                  end,
                })

                -- Extend LSP capabilities for autocompletion
                -- https://github.com/hrsh7th/nvim-cmp
                -- https://github.com/hrsh7th/cmp-nvim-lsp
                local capabilities = require('cmp_nvim_lsp').default_capabilities()
                vim.lsp.config('*', {
                  capabilities = capabilities
                })

                -- See also: https://www.reddit.com/r/neovim/comments/1kq8jxb/comment/mt5u6gs/
                vim.api.nvim_create_autocmd("CursorHold", {
                  callback = function()
                    vim.diagnostic.open_float(nil, { focusable = false, source = "if_many" })
                  end,
                })
              '';
            }) # }}}
            (usePlugin (nvim-treesitter.withPlugins ( # {{{
              plugins: with plugins; [ # {{{
                awk
                bash
                c
                cmake
                cpp
                css
                diff
                dockerfile
                git_config
                git_rebase
                gitcommit
                gitignore
                go
                graphql
                hcl
                html
                jinja
                json
                latex
                lua
                make
                markdown
                nix
                proto
                python
                rust
                rst
                toml
                yaml
              ] # }}}
            )) {
              config = # lua
              ''
                -- Treesitter configuration for better syntax highlighting and code manipulation
                -- https://github.com/nvim-treesitter/nvim-treesitter
                -- https://github.com/nvim-treesitter/nvim-treesitter-textobjects/
                vim.treesitter.language.register("hcl", "opentofu")

                require('nvim-treesitter').setup({})

                -- Enable features via autocommands for modern nvim-treesitter
                vim.api.nvim_create_autocmd("FileType", {
                    group = augroup,
                    pattern = "*",
                    callback = function()
                        pcall(vim.treesitter.start)
                        vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
                        vim.wo[0][0].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
                        vim.wo[0][0].foldmethod = 'expr'
                    end,
                })
              '';
            }) # }}}
            (usePlugin inlay-hint-nvim {
              config = ''
                require('inlay-hint').setup({
                })
              '';
            })
            nvim-treesitter-textobjects
            undotree
            vim-airline
            vim-fugitive
            {
              plugin = vim-airline-themes;
              type = "viml";
              config = "let g:airline_theme = 'papercolor'";
            }
            {
              plugin = vim-desert256;
              /*
              config = ''
                colorscheme desert256

                " Fix status line color since ~April 2025:
                " See https://github.com/neovim/neovim/pull/29976
                hi StatusLine gui=nocombine
              '';
              */
            }
            {
              plugin = vim-lucius;
              type = "viml";
              config = ''
                set background=light
                colorscheme lucius
                LuciusWhite

                hi link CocHintFloat DiagnosticHint
                hi link CocInfoFloat DiagnosticInfo
                hi link CocWarningFloat DiagnosticWarning
                hi link CocErrorFloat DiagnosticError

                let g:fzf_colors =
                  \ { 'fg':         ['fg', 'Normal'],
                    \ 'bg':         ['bg', 'Normal'],
                    \ 'hl':         ['fg', 'Comment'],
                    \ 'fg+':        ['fg', 'CursorLine', 'CursorColumn', 'Normal'],
                    \ 'bg+':        ['bg', 'CursorLine', 'CursorColumn'],
                    \ 'hl+':        ['fg', 'Statement'],
                    \ 'info':       ['fg', 'PreProc'],
                    \ 'border':     ['fg', 'Ignore'],
                    \ 'prompt':     ['fg', 'Conditional'],
                    \ 'pointer':    ['fg', 'Exception'],
                    \ 'marker':     ['fg', 'Keyword'],
                    \ 'spinner':    ['fg', 'Label'],
                    \ 'header':     ['fg', 'Comment'] }
              '';
            }
            vim-signature
            {
              plugin = vim-sneak;
              type = "viml";
              config = "let g:sneak#label = 1"; # easy-motion like
            }
          ];
          extraConfig = ''
            set nocp
            set backspace=indent,eol,start
            set showmatch
            set nohlsearch
            set softtabstop=4
            set sw=4
            set expandtab
            set ruler
            set showmode
            set ul=200
            set cindent
            set autoindent
            set nobackup
            set history=50
            set wildmenu
            set ttyfast
            set incsearch
            set cursorline
            set nowrap
            set linebreak
            set laststatus=2 " Always show the statusline
            set encoding=utf-8
            set t_Co=256
            set title

            if has("mouse")
                set mouse=a
            endif

            if has("syntax")
                syntax on
            endif

            if exists(':GuiFont')
                " Use GuiFont! to ignore font errors
                GuiFont 'Inconsolata Nerd Font Mono':h${toString config.clan-destiny.fixedWidthFontSize}
            endif

            au BufRead,BufNewFile *.blt,*.rtx,*.cw[sp] setl ft=c
            au BufRead,BufNewFile *.ino setl ft=cpp
            au BufRead,BufNewFile *.rb setl ts=2 sts=2 sw=2
            au BufRead,BufNewFile *.pp setl ft=puppet
            au BufRead,BufNewFile *.go setl ts=8 sts=8 sw=8 expandtab ft=go
            au BufRead,BufNewFile *.coffee setl ts=2 sts=2 sw=2 ft=coffee
            au BufRead,BufNewFile *.jade setl ts=2 sts=2 sw=2 ft=jade
            au BufRead,BufNewFile *.avsc setl ts=2 sts=2 sw=2 ft=json
            au BufRead,BufNewFile *.nix setl ts=2 sts=2 sw=2 ft=nix
            au BufRead,BufNewFile *.html,*.css setl ts=2 sts=2 sw=2
            au BufRead,BufNewFile *.smali setl ft=smali
            au BufRead,BufNewFile *.thrift setl ft=thrift
            au BufRead,BufNewFile *.tofu,*.tf setl ts=2 sts=2 sw=2 ft=opentofu

            """ Functions

            function ToggleLineNumbers()
              let current_window = win_getid()
              let current_view = winsaveview()
              tabdo windo set invnumber
              call win_gotoid(current_window)
              call winrestview(current_view)
            endfunction

            function GithubPermalink()
              " Get the current filename and line number
              let current_file = expand("%")
              let current_line = line(".")

              " Get the git repository root directory
              let git_root = system("git rev-parse --show-toplevel")
              let git_root = substitute(git_root, '\n\+$', ''', ''')

              " Make the file path relative to the git repository root
              let relative_file_path = substitute(current_file, '^' . git_root . '/', ''', ''')

              " Get the forge URL of the current repository, fwiw I have tried
              " and failed to split this on multiple lines:
              let github_url = system("git remote -v | awk '/github.com|git.clan.lol/ { if ($2 ~ /^https/) { print(substr($2, 0, length($2) - 4) \"/\"); } else { print(\"https://\" gensub(/^git(ea)?@([^:]+):(.+).git$/, \"\\\\2/\\\\3\", \"g\", $2) \"/\"); } }' | tail -n1")
              let github_url = substitute(github_url, '\n\+$', ''', ''')

              " Get the commit SHA for origin/main
              let commit_sha = system("for each in {upstream,origin}/{main,master}; do { git rev-parse --quiet --verify --revs-only $each && break; }; done ")
              let commit_sha = substitute(commit_sha, '\n\+$', ''', ''')

              " Construct the GitHub permalink
              let github_permalink = github_url . "blob/" . commit_sha . "/" . relative_file_path . "#L" . current_line
              return github_permalink
            endfunction

            function CopyGithubPermalink()
              let github_permalink = GithubPermalink()
              call system('printf "' . github_permalink . '" | ${clipboardCmd}')
            endfunction

            function LocalPath()
              let current_file = expand("%:p")
              let current_line = line(".")

              let git_root = system("git rev-parse --show-toplevel")
              let git_root = substitute(git_root, '\n\+$', ''', ''')

              let relative_file_path = substitute(current_file, '^' . git_root . '/', ''', ''')

              return relative_file_path . ":" . current_line
            endfunction

            function CopyLocalPath()
              let local_path = LocalPath()
              call system('printf "' . local_path . '" | ${clipboardCmd}')
            endfunction

            """ Mappings

            noremap Q gq
            noremap <Leader>t "*
            noremap <Leader>d "+
            noremap <silent> <Leader>n :call ToggleLineNumbers()<CR>
            noremap <silent> <Leader>lw :call CopyGithubPermalink()<CR>
            noremap <silent> <Leader>ll :call CopyLocalPath()<CR>
            noremap <silent> <Leader>h :set invhlsearch<CR>
            noremap <silent> <Leader>w :set invwrap<CR>
            noremap <silent> <Leader>c :set invcursorcolumn<CR>
            vnoremap <silent> <Leader>s :'<,'>!sort<CR>
            noremap <silent> <Leader>u :UndotreeToggle<CR>
            nnoremap <silent> <C-j> :tabnext<CR>
            nnoremap <silent> <C-k> :tabprevious<CR>

            nnoremap <silent> <Leader>b :DapToggleBreakpoint<CR>
            vnoremap <silent> <Leader>de <Cmd>lua require("dapui").eval()<CR>
            nnoremap <silent> <Leader>fr :FzfLua lsp_references<CR>
            nnoremap <silent> <Leader>fg :FzfLua grep<CR>

            nnoremap <silent> <C-p> :FzfLua files<CR>
            nnoremap <silent> <C-b> :FzfLua buffers<CR>
          '';
          initLua = ''
            vim.o.foldlevelstart = 99 -- start with all folds opened

            -- Title the window after the git checkout. Our worktrees live in a
            -- <repo>/<worktree> layout (e.g. clan-destiny/wip), where the
            -- checkout directory is named after its branch; there we want both
            -- the repo (the checkout's parent) and the worktree, whereas a
            -- plain repo (e.g. projs/destiny-config) should show just its own
            -- name. `vim.fs.root` walks up from the cwd to the directory
            -- holding `.git`; outside any git repo we fall back to the cwd name.
            --
            -- We treat the checkout as a worktree when any of these hold:
            --   * `.git` is a *file* (a linked worktree points at its gitdir);
            --   * `.git/worktrees/` is non-empty (the repo has linked
            --     worktrees, so even a detached main checkout like clan-core
            --     /main belongs to the layout);
            --   * the checked-out branch matches the directory name (the
            --     convention's single-worktree case, indistinguishable on disk
            --     from a plain repo but for that naming).
            function _G.titledir()
              local cwd = vim.fn.getcwd()
              local root = vim.fs.root(cwd, ".git")
              if not root then
                return vim.fn.fnamemodify(cwd, ":t")
              end
              local name = vim.fn.fnamemodify(root, ":t")
              local dotgit = root .. "/.git"
              local inWorktree = vim.fn.filereadable(dotgit) == 1
              if not inWorktree then
                local worktrees = dotgit .. "/worktrees"
                inWorktree = vim.fn.isdirectory(worktrees) == 1
                  and not vim.tbl_isempty(vim.fn.readdir(worktrees))
              end
              if not inWorktree and vim.fn.filereadable(dotgit .. "/HEAD") == 1 then
                local head = vim.fn.readfile(dotgit .. "/HEAD")
                local branch = head[1] and head[1]:match("^ref: refs/heads/(.*)$")
                inWorktree = branch == name
              end
              if inWorktree then
                return vim.fn.fnamemodify(root, ":h:t") .. "/" .. name
              end
              return name
            end
            vim.opt.titlestring = [[%{v:lua.titledir()}/%f %h%m%r%w]]
            vim.opt.updatetime = 300

            if vim.g.neovide then
              vim.o.guifont = "Inconsolata_Nerd_Font_Mono:h${toString config.clan-destiny.fixedWidthFontSize}"
              vim.g.neovide_cursor_animation_length = 0
            end
          '';
        }; # }}}

        programs.nix-index = {
          enable = true;
          # I don't need nix-index's advice every time I mistype a command:
          enableBashIntegration = false;
          enableFishIntegration = false;
          enableZshIntegration = false;
        };

        programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          settings = destiny-config.lib.sshMatchBlocks // {
            "Host codereview.qt-project.org" = {
              Port = 29418;
              User = "lopter";
              PubkeyAcceptedKeyTypes = "+ssh-rsa";
            };
            "Host *" = {
              Compression = true;
              ControlMaster = "auto";
              ControlPath =
                if isDarwin
                then "/Users/${user}/.ssh/master-%r@%h:%p"
                else "/run/user/${toString usergroups.users.${user}.uid}/ssh/master-%r@%h:%p";
              ControlPersist = "10m";
              ForwardAgent = false;
              ServerAliveInterval = 20;
              ServerAliveCountMax = 3;
              VisualHostKey = "yes";
            };
          };
        };

        programs.tmux = {
          enable = true;
          extraConfig = ''
            set-window-option -g mode-keys emacs
            set-option -g history-limit 10000
            set -g escape-time 10
          '';
        };

        programs.zoxide = {
          enable = true;
          options = [ "--cmd" "j" ];
          enableBashIntegration = true;
          enableZshIntegration = true;
        };

        programs.zsh = { # {{{
          defaultKeymap = "emacs";
          enable = true;
          envExtra = attrsToEnvironmentString {
            attrs = environ;
            export = true;
          };
          history = {
            append = true;
            ignoreDups = true;
            size = 1000;
            save = 10000;
          };
          shellAliases = {
            ls = "ls -NFh --group-directories-first --color=auto";
          };
          initContent = ''
            PROMPT=$'%m:%j:%{\e[0;32m%}%~%{\e[0m%}%(?.%#.%{\e[1;34m%}%#%{\e[0m%}) '

            setopt EXTENDED_GLOB

            ulimit -c unlimited
            ulimit -n 4096

            setopt HIST_REDUCE_BLANKS
            HIST_ARCHIVE_DIR="''${HOME}/archives/zsh"
            HIST_HOSTNAME="$(hostname -s)"
            zshaddhistory() {
              # NOTE: We should defer that to a more complex program that could write
              #       that in a more structured & append-only format and eventually offer
              #       more advanced features like archiving, securing and agreggating
              #       history through a central location.
              local histline=$1

              local year_month=$(date "+%Y-%m")
              local cur_dir="''${HIST_ARCHIVE_DIR}/''${year_month}"
              mkdir -p "''${cur_dir}"

              if [ $(print -rn -- "''${histline}" | grep -c "^[[:space:]]*$") -eq 0 ]; then
                  local cur_time=$(date "+%H:%M:%S%z")
                  local cur_file="''${year_month}-$(date "+%d")_''${USER}_''${HIST_HOSTNAME}.log"
                  print -rn -- "''${cur_time} ''${histline}" >> "''${cur_dir}/''${cur_file}"
              fi
            }

            alias p="ipython"
            alias pu="pushd"
            alias po="popd"
            alias d="dirs -v"

            if [ -f ~/.config/dirstack.zsh ]; then
              . ~/.config/dirstack.zsh
            else
              dirs \
                ~/src/nix/{clan-core,nixpkgs} \
                ~/projs/clan-destiny \
                ~/projs/clan-destiny/library/nix/packages/fly-io-pop \
                ~/projs/destiny-{core,config} \
                ~/projs/destiny-core/library/rust/blogon
            fi

            chelp() { cmake --help-command $1 | rst2html.py -q | lynx -stdin }

            pclip() { env PASSWORD_STORE_X_SELECTION=clipboard pass "$@" }
            compdef _pass pclip

            git() {
              { [ $# -eq 1 ] && [ "$1" = "root" ] ; } && {
                  command git rev-parse --show-toplevel;
                  return;
              }

              { [ $# -eq 1 ] && [ "$1" = "branch" ]; } && {
                  command git branch -vv;
                  return;
              }

              { [ "$1" = "diff" ] || [ "$1" = "show" ] ; } && {
                  local subcmd="$1"
                  shift
                  local files="$(command git "$subcmd" --name-only --format= "$@")"
                  local total=$(echo "$files" | wc -l)
                  local lock_files=$(echo "$files" | awk '/.*\.lock/ { matched++ } BEGIN { matched = 0 } END { print matched }')

                  # Avoid empty output when only lock files changed
                  [ $lock_files -eq $total ] && {
                      command git "$subcmd" "$@";
                  } || {
                      command git "$subcmd" "$@" ":(exclude)*.lock";
                  }
                  return;
              }

              command git "$@";
            }

            ffmergeav() {
              [ $# -eq 3 ] || {
                  printf >&2 "Usage: ffmergeav audio video output\n";
                  return 1;
              }
              ffmpeg -i "$1" -i "$2" -c:a copy -c:v copy "$3"
            }

            firefox-dev() {
              mkdir -p "$MY_BUILD/firefox"
              firefox --new-instance --devtools --profile "$MY_BUILD/firefox"
            }

            mosh() {
              command mosh -p ${toString ports.mosh.from}:${toString ports.mosh.to} "$@"
            }

            nix-prefetch-github() {
              command nix-prefetch-github --no-deep-clone --nix "@"
            }

            tree() {
              command tree --dirsfirst --gitignore -FC "$@"
            }

            tl() {
              tree "$@" | less -FRX
            }
          '';
        }; # }}}

        # This value determines the Home Manager release that your
        # configuration is compatible with. This helps avoid breakage
        # when a new Home Manager release introduces backwards
        # incompatible changes.
        #
        # You can update Home Manager without changing this value. See
        # the Home Manager release notes for a list of state version
        # changes in each release.
        home.stateVersion = "22.05";

        services.gpg-agent = {
          enable = true;
          enableBashIntegration = true;
          enableSshSupport = true;
          enableScDaemon = true;
          enableZshIntegration = true;
        };

        services.syncthing =
        {
          enable = true;
          cert = syncthingCert;
          key = syncthingKey;
          overrideDevices = true;
          overrideFolders = true;
          settings =
          let
            devices = {
              syncthing-kal-cdg-jellicent.id = "6QXNLTA-ZX5OXFX-AFSJ6NR-2UTAU4U-AESLK63-2X2S3XN-ZJRL7YP-4B4L2QM";
              syncthing-kal-sfo-ashpool.id = "NSDD5RA-GNXQEOX-ISYW2ZE-TLUY7M7-HJ676HN-H3B6JGQ-TS5B4ZF-HZLJMQH";
            };
          in
          {
            inherit devices;
            defaults.ignores.lines = [
              "#include ignore-patterns.txt"
            ];
            folders.syncthing = {
              path =
                if isDarwin
                then "${config.home.homeDirectory}/syncthing"
                else "/stash/home/${user}/syncthing";
              label = "syncthing";
              devices = builtins.filter (name: name != hostName) (builtins.attrNames devices);
              autoNormalize = false;
              caseSensitiveFS = true;
            };
          };
        };
      };
    };

  nix.gc.automatic = lib.mkForce false;
  nix.settings.allowed-users = [ user ];

  users.users."${user}".openssh.authorizedKeys.keys = [
    userAuthorizedSSHKey
  ];

}

# vim: set fdm=marker:
