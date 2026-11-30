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
    catppuccin
    clan-core
    destiny-core
    llm-agents
    nixos-t2-iso
    nixpkgs-mindforger
    plasma-manager
    ;
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (config.lib.clan-destiny.nixpkgs) multiverse;

  user = "kal";

  sandboxRunPaths = config.clan-destiny.ai-agents.ssh-ca.requester.sandboxRunPaths;

  # Mozilla only ships Widevine for x86_64, so Firefox's GMP downloader has
  # nothing to fetch on aarch64. nixpkgs' widevine-cdm packages the ChromeOS
  # (LaCrOS) arm64 CDM the way AsahiLinux/widevine-installer does (see
  # pkgs/by-name/wi/widevine-cdm/aarch64-linux.nix). Firefox loads a GMP from
  # each directory listed in MOZ_GMP_PATH, provided the directory is named
  # after the value of media.gmp-widevinecdm.version.
  widevineFirefox = pkgs.runCommand "widevine-firefox-${pkgs.widevine-cdm.version}" { } ''
    cdm=${pkgs.widevine-cdm}/share/google/chrome/WidevineCdm
    mkdir -p $out/gmp-widevinecdm/system-installed
    ln -s $cdm/manifest.json $out/gmp-widevinecdm/system-installed/
    ln -s $cdm/_platform_specific/linux_arm64/libwidevinecdm.so $out/gmp-widevinecdm/system-installed/
  '';

  # Same prefs as widevine-installer's conf/gmpwidevine.js. They go through
  # the wrapper's mozilla.cfg so every profile gets them, and `pref` (rather
  # than `lockPref`) keeps them changeable from about:config.
  widevinePrefs = ''
    pref("media.gmp-widevinecdm.version", "system-installed");
    pref("media.gmp-widevinecdm.visible", true);
    pref("media.gmp-widevinecdm.enabled", true);
    pref("media.gmp-widevinecdm.autoupdate", false);
    pref("media.eme.enabled", true);
    pref("media.eme.encrypted-media-encryption-scheme.enabled", true);
  '';

  firefoxWithWidevine =
    (pkgs.firefox.override { extraPrefs = widevinePrefs; }).overrideAttrs (prev: {
      buildCommand = prev.buildCommand + ''
        wrapProgram "$out/bin/firefox" \
          --set MOZ_GMP_PATH "${widevineFirefox}/gmp-widevinecdm/system-installed"
      '';
    });
in
{
  imports = [
    catppuccin.nixosModules.catppuccin

    self.nixosModules.fonts
    self.nixosModules.kde
  ];

  catppuccin.enable = true;
  catppuccin.autoEnable = false;

  # If manpages are installed then build the index
  # so that `man -k` and `apropos` work:
  documentation.man.cache.enable = config.documentation.man.enable;

  home-manager.sharedModules = [
    catppuccin.homeModules.catppuccin
    plasma-manager.homeModules.plasma-manager
  ];

  home-manager.users."${user}" =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      nixpkgs.overlays =
      let
        nixpkgs-mindforger' = import nixpkgs-mindforger {
          inherit system;
          config.permittedInsecurePackages = [ "qtwebengine-5.15.19" ];
        };
        mindforger = _final: _prev: {
          inherit (nixpkgs-mindforger') mindforger;
        };
      in
        [ mindforger ];

      home.packages =
        with pkgs;
        [
          distrobox
          easytag
          gnucash
          grim
          imagemagick
          inkscape
          kdePackages.krdc
          mercurial
          mindforger
          moonlight-qt
          ncmpcpp
          okteta
          openbao
          (pass.override { waylandSupport = true; })
          picard
          piper
          signal-desktop
          slurp
          ungoogled-chromium
          unzip
          wl-clipboard
          zeal
        ]
        ++ lib.optionals (!pkgs.stdenv.hostPlatform.isAarch64) [
          tidal-hifi
        ]
        ++ [
          clan-core.packages.${system}.clan-cli

          # Those break easily on unstable so let's just pull whatever was last
          # successfully cached by Hydra thanks to nixpkgs-multiverse:
          multiverse.fast.latest.libreoffice-qt
          multiverse.fast.latest.unoconv
          multiverse.fast.latest.zotero

          plasma-manager.packages.${system}.rc2nix

          (pkgs.callPackage "${nixos-t2-iso}/nix/pkgs/firmware-script.nix" { })

          # claude-gui-sandbox and claude-desktop-sandbox exec claude-sandbox
          # by store path, so the SHARED_CLAUDE_TMP it needs has to be set on
          # the outer scripts.
          #
          # claude-desktop is kept out of $out/bin so that the profile offers
          # no unsandboxed entry point: it is reachable only through
          # claude-desktop-sandbox, and its desktop entry (also the
          # x-scheme-handler/claude sign-in callback) is rewritten to go
          # through the sandbox too.
          (pkgs.symlinkJoin {
            name = "claude-sandbox-wrapped";
            paths = [
              destiny-core.packages.${system}.claude-sandbox
              destiny-core.packages.${system}.claude-gui-sandbox
              destiny-core.packages.${system}.claude-desktop-sandbox
              llm-agents.packages.${system}.claude-desktop
            ];
            nativeBuildInputs = [
              pkgs.makeWrapper
              pkgs.lndir
            ];
            postBuild = ''
              wrapProgram $out/bin/claude-sandbox \
                  --set SHARED_CLAUDE_TMP ${config.programs.bash.sessionVariables.SHARED_CLAUDE_TMP} \
                  --set CLAUDE_SANDBOX_RUN_PATHS ${lib.escapeShellArg (lib.concatLines sandboxRunPaths)}
              wrapProgram $out/bin/claude-gui-sandbox \
                  --set SHARED_CLAUDE_TMP ${config.programs.bash.sessionVariables.SHARED_CLAUDE_TMP} \
                  --set CLAUDE_SANDBOX_RUN_PATHS ${lib.escapeShellArg (lib.concatLines sandboxRunPaths)}

              # claude-sandbox looks its payload up on PATH inside the
              # sandbox (bwrap inherits the environment and binds /nix
              # read-only), so claude-desktop only has to be on this
              # wrapper's PATH rather than installed in the profile.
              wrapProgram $out/bin/claude-desktop-sandbox \
                  --set SHARED_CLAUDE_TMP ${config.programs.bash.sessionVariables.SHARED_CLAUDE_TMP} \
                  --set CLAUDE_SANDBOX_RUN_PATHS ${lib.escapeShellArg (lib.concatLines sandboxRunPaths)} \
                  --prefix PATH : ${llm-agents.packages.${system}.claude-desktop}/bin
              rm $out/bin/claude-desktop

              # claude-desktop ships `share` as a symlink, which lndir keeps
              # as is, so turn it into a real tree before replacing entries.
              if [ -L $out/share ]; then
                target=$(readlink -f $out/share)
                rm $out/share
                mkdir $out/share
                lndir -silent $target $out/share
              fi

              for entry in $out/share/applications/*.desktop; do
                src=$(readlink -f "$entry")
                rm "$entry"
                sed 's|^Exec=claude-desktop |Exec=claude-desktop-sandbox |' \
                    "$src" > "$entry"
              done
            '';
          })
        ];

      # Gives claude a chromium window that the user can drive too. The
      # browser is a child of the MCP server, so it runs in the same sandbox
      # as claude and is controlled over a pipe instead of a TCP port.
      programs.claude-code.mcpServers.chromium.command = lib.getExe (
        pkgs.writeShellApplication {
          name = "claude-chromium-mcp";
          runtimeInputs = with pkgs; [
            coreutils
            playwright-mcp
          ];
          text = ''
            runtime_dir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
            wayland_display="''${WAYLAND_DISPLAY:-wayland-0}"
            case "$wayland_display" in
                /*) wayland_socket="$wayland_display" ;;
                *) wayland_socket="$runtime_dir/$wayland_display" ;;
            esac

            [ -S "$wayland_socket" ] || {
                printf >&2 "%s: no Wayland socket at %s; chromium needs a display, start claude through claude-gui-sandbox to get one\n" \
                    "$(basename "$0")" "$wayland_socket"
                exit 1
            }

            # Page snapshots otherwise go to the current directory.
            output_dir="$(mktemp -d "''${TMPDIR:-/tmp}/claude-chromium-mcp.XXXXXX")"

            # --isolated: the profile, and any login in it, is gone once
            # the browser is closed.
            # --sandbox: Playwright turns chromium's own sandbox off by
            # default.
            exec playwright-mcp \
                --executable-path ${lib.getExe pkgs.ungoogled-chromium} \
                --isolated \
                --sandbox \
                --output-dir "$output_dir" \
                "$@"
          '';
        }
      );

      # TODO: migrate to the XDG default by moving ~/.mozilla/firefox to
      # $XDG_CONFIG_HOME/mozilla/firefox on each host, then drop this line.
      programs.firefox.configPath = ".mozilla/firefox";
      # On x86_64 Firefox fetches Widevine from Mozilla by itself.
      programs.firefox.package = lib.mkIf pkgs.stdenv.hostPlatform.isAarch64 firefoxWithWidevine;

      programs.konsole = {
        enable = true;
        defaultProfile = "Catppuccin";
        profiles.Catppuccin = {
          font.name = "Inconsolata Nerd Font Mono";
          font.size = config.clan-destiny.fixedWidthFontSize;
          colorScheme = "Catppuccin-Late";
          extraConfig.Scrolling.HistorySize = lib.mkDefault 10000;
        };
      };

      programs.plasma = { # {{{
        enable = true;

        #
        # Some high-level settings:
        #
        workspace = {
          clickItemTo = "open"; # If you liked the click-to-open default from plasma 5
          lookAndFeel = "org.kde.breeze.desktop";
          cursor = {
            theme = "Bibata-Modern-Ice";
            size = 32;
          };
          iconTheme = "breeze";
          # wallpaperPlainColor = "0,0,0,0";
          wallpaper = "/stash/home/kal/cu/wp/banksy-tv-heads.jpg";
        };

        hotkeys.commands."launch-konsole" = {
          name = "Launch Konsole";
          key = "Meta+Space";
          command = "konsole";
        };

        fonts = {
          fixedWidth = {
            family = "Inconsolata Nerd Font Propo";
            pointSize = config.clan-destiny.fixedWidthFontSize;
          };
        };

        input.keyboard = {
          repeatDelay = 180; # delay in ms
          repeatRate = 60; # repeat per sec
          options = [
            "compose:ralt"
            "compose:rwin"
            "caps:escape"
          ];
        };

        panels = [
          # {{{
          # Windows-like panel at the bottom
          {
            location = "bottom";
            screen = "all";
            widgets = [
              {
                kickoff = {
                  sortAlphabetically = true;
                  icon = "nix-snowflake-white";
                };
              }

              {
                iconTasks = {
                  launchers = [
                  ];
                };
              }

              "org.kde.plasma.marginsseparator"
              {
                digitalClock = {
                  calendar.firstDayOfWeek = "sunday";
                  time.format = "24h";
                  timeZone = {
                    format = "offset";
                    selected = [
                      "America/Los_Angeles"
                      "America/New_York"
                      "Europe/Paris"
                      "UTC"
                    ];
                  };
                };
              }
              {
                systemTray.items = {
                  shown = [
                    "org.kde.plasma.battery"
                    "org.kde.plasma.bluetooth"
                    "org.kde.plasma.networkmanagement"
                    "org.kde.plasma.volume"
                  ];
                  hidden = [
                  ];
                };
              }
            ];
            hiding = "autohide";
          }
          # Application name, Global menu and Song information and playback controls at the top
          {
            location = "top";
            screen = "all";
            height = 26;
            widgets = [
              {
                applicationTitleBar = {
                  behavior = {
                    activeTaskSource = "activeTask";
                  };
                  layout = {
                    elements = [ "windowTitle" ];
                    horizontalAlignment = "left";
                    showDisabledElements = "deactivated";
                    verticalAlignment = "center";
                  };
                  overrideForMaximized.enable = false;
                  titleReplacements = [
                    {
                      type = "regexp";
                      originalTitle = "^Brave Web Browser$";
                      newTitle = "Brave";
                    }
                    {
                      type = "regexp";
                      originalTitle = ''\\bDolphin\\b'';
                      newTitle = "File manager";
                    }
                  ];
                  windowTitle = {
                    font = {
                      bold = false;
                      fit = "fixedSize";
                      size = 12;
                    };
                    hideEmptyTitle = true;
                    margins = {
                      bottom = 0;
                      left = 10;
                      right = 5;
                      top = 0;
                    };
                    source = "appName";
                  };
                };
              }
              "org.kde.plasma.appmenu"
              "org.kde.plasma.panelspacer"
              {
                plasmusicToolbar = {
                  panelIcon = {
                    albumCover = {
                      useAsIcon = false;
                      radius = 8;
                    };
                    icon = "view-media-track";
                  };
                  playbackSource = "auto";
                  musicControls.showPlaybackControls = true;
                  songText = {
                    displayInSeparateLines = false;
                    maximumWidth = 640;
                    scrolling = {
                      behavior = "alwaysScroll";
                      speed = 3;
                    };
                  };
                };
              }
            ];
          }
        ]; # }}}

        powerdevil =
          let
            AC = {
              powerButtonAction = "nothing";
              autoSuspend.action = "nothing";
              whenSleepingEnter = "standby";
              whenLaptopLidClosed = "sleep";
              turnOffDisplay.idleTimeout = 60 * 5;
            };
            battery = AC // {
              turnOffDisplay = {
                idleTimeout = 600;
                idleTimeoutWhenLocked = "immediately";
              };
              dimDisplay = {
                enable = true;
                idleTimeout = 60 * 5;
              };
            };
          in
          {
            inherit AC battery;
            lowBattery = battery // {
              autoSuspend = {
                idleTimeout = 60 * 10;
                action = "sleep";
              };
            };
          };

        kwin = {
          edgeBarrier = 0; # Disables the edge-barriers introduced in plasma 6.1
          effects.desktopSwitching.animation = "off";
          cornerBarrier = false;

          # The way tilling works with Polonium is so
          # far off i3 that I am better without it.
          scripts.polonium.enable = false;

          virtualDesktops = {
            rows = 1;
            number = 10;
          };
        };

        kscreenlocker = {
          lockOnResume = true;
          timeout = 10;
        };

        #
        # Some mid-level settings:
        #
        shortcuts =
          let
            repeat =
              action: shortcut: count:
              let
                mkEntry =
                  i:
                  let
                    n = i + 1;
                  in
                  {
                    name = "${action} ${toString n}";
                    value = "${shortcut}+${if n == 10 then "0" else toString n}";
                  };
                items = lib.genList mkEntry count;
              in
              lib.listToAttrs items;
          in
          {
            "services/org.kde.krunner.desktop" = {
              "_launch" = "Meta+R";
            };
            ksmserver = {
              "Lock Session" = [
                "Favorites"
                "Eject"
                "ScrollLock"
              ];
            };
            kwin = {
              "Expose" = "Meta+,";
              "Window Fullscreen" = "Meta+F";
              "Window Maximize" = "Meta+M";
              "Window Maximize Vertically" = "Meta+B";
              "Window Maximize Horizontally" = "Meta+Shift+B";
              "Minimize Window" = "Meta+N";
              "Switch Window Down" = "Meta+J";
              "Switch Window Left" = "Meta+H";
              "Switch Window Right" = "Meta+L";
              "Switch Window Up" = "Meta+K";
              "Switch to Screen 0" = "Ctrl+1";
              "Switch to Screen 1" = "Ctrl+2";
              "Window to Desktop 1" = "Meta+!";
              "Window to Desktop 2" = "Meta+@";
              "Window to Desktop 3" = "Meta+#";
              "Window to Desktop 4" = "Meta+$";
              "Window to Desktop 5" = "Meta+%";
              "Window to Desktop 6" = "Meta+^";
              "Window to Desktop 7" = "Meta+&";
              "Window to Desktop 8" = "Meta+*";
              "Window to Desktop 9" = "Meta+(";
              "Window to Desktop 10" = "Meta+)";
              "view_actual_size" = "Alt+0";
              "view_zoom_in" = "Alt++";
              "view_zoom_out" = "Alt+-";
            } // (repeat "Switch to Desktop" "Meta" 10);
            org_kde_powerdevil = {
              "powerProfile" = "Meta+/";
            };
            plasmashell = {
              "activate application launcher" = "Meta+O";
            };
          };

        #
        # Some low-level settings:
        #
        configFile = {
          baloofilerc."Basic Settings"."Indexing-Enabled" = false;
          kwalletrc.Wallet.Enabled = false;
          kwinrc."org.kde.kdecoration2".ButtonsOnLeft = "SF";
          kwinrc.Desktops.Number = {
            value = 10;
            # Forces kde to not change this value (even through the settings app).
            immutable = true;
          };
          kscreenlockerrc = {
            Greeter.WallpaperPlugin = "org.kde.potd";
            "Greeter/Wallpaper/org.kde.potd/General".Provider = lib.mkDefault "wcpotd";
          };
        };
      }; # }}}

      programs.mpv.scripts = [
        pkgs.mpvScripts.mpris
      ];

      services.gpg-agent.pinentry.package = pkgs.pinentry-qt;

      services.syncthing.tray = {
        enable = true;
        package = pkgs.syncthingtray;
      };

      xdg.userDirs = {
        enable = true;
        setSessionVariables = false;

        desktop = "/tmp/${user}/tmp";
        documents = "${config.home.homeDirectory}/archives";
        download = "/tmp/${user}/tmp";
        music = "/media/hsrv-sfo-ashpool/goinfre/music";
        pictures = "/stash/goinfre/photos";
        publicShare = "/stash/home/${user}/www";
        videos = "/stash/goinfre";
      };

      programs.zsh.initContent = lib.mkAfter ''
        playing() {
          mpc \
              -h "''${1:-"localhost"}" \
              current \
              -f "/me is playing %artist% :: %album% :: %title%" \
          | xclip
        }

        http-server() {
          (
            iptables -I INPUT -p tcp --dport 8000 -j ACCEPT
            trap "iptables -D INPUT -p tcp --dport 8000 -j ACCEPT" EXIT
            python -m http.server
            exit $?
          )
        }
      '';
    };

  programs.nix-ld.enable = true;

  services.ratbagd.enable = true;

  security.sudo.extraConfig = ''
    ${user}   ALL=(ALL) ALL
  '';

  systemd.user.tmpfiles.users."${user}".rules = [
    "d /run/user/%U/ssh 0700 ${user} ${user} - -"
    "d /tmp/${user} 0700 ${user} ${user} - -"
    "d /tmp/${user}/build 0700 ${user} ${user} - -"
    "d /tmp/${user}/claude 0700 ${user} ${user} bmBM:26w -"
    "d /tmp/${user}/tmp 0700 ${user} ${user} bmBM:26w -"
  ];

  # Created at the system level (root) because the parent /stash/home/${user} is
  # root-owned; systemd.user.tmpfiles runs as ${user} and can't write there.
  systemd.tmpfiles.rules = [
    "d /stash/home/${user}/syncthing 0700 ${user} ${user} - -"
    "f /stash/home/${user}/syncthing/.stignore 0600 ${user} ${user} - #include ignore-patterns.txt\\x0a"
  ];

  systemd.user.services."syncthing-init-ignores-${user}" = {
    description = "Syncthing ignores files setup";
    before = [ "syncthing.service" ];
    wantedBy = [ "default.target" ];
    serviceConfig = {
      RemainAfterExit = true;
      Type = "oneshot";
      ExecStart = "${lib.getExe self.packages.${system}.syncthing-init-ignore-service} ${lib.escapeShellArg user}";
    };
  };

  users.users."${user}" =
  let
    subIdRangeStart = lib.fromHexString "0x1000000";
    subIdRangeSize = lib.fromHexString "0x100000"; # default of 0x10000 is not enough
  in
  {
    extraGroups = lib.mkIf config.virtualisation.podman.enable [ "podman" ];
    subUidRanges = [
      {
        startUid = subIdRangeStart;
        count = subIdRangeSize;
      }
    ];
    subGidRanges = [
      {
        startGid = subIdRangeStart;
        count = subIdRangeSize;
      }
    ];
  };

  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
  };

}

# vim: set fdm=marker:
