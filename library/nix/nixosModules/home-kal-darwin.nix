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
    ;

  user = "kal";
in
{
  imports = [
    self.darwinModules.fonts
  ];

  home-manager.sharedModules = [
    catppuccin.homeModules.catppuccin
  ];

  security.pam.services.sudo_local.touchIdAuth = true;

  system.primaryUser = user;
  system.defaults.NSGlobalDomain = {
    InitialKeyRepeat = 10;
    KeyRepeat = 1;
    ApplePressAndHoldEnabled = false; # https://github.com/equalsraf/neovim-qt/issues/617
    "com.apple.mouse.tapBehavior" = 1;
  };

  homebrew = {
    inherit user;
    enable = true;
    onActivation.autoUpdate = true;
    onActivation.upgrade = true;
    taps = [
      {
        name = "lizardbyte/homebrew";
        trusted = true;
      }
    ];
    brews = [
      {
        name = "LizardByte/homebrew/sunshine";
        start_service = true;
        restart_service = "changed";
      }
    ];
    casks = [
      {
        name = "firefox";
      }
      {
        name = "tidal";
      }
    ];
  };

  users.users."${user}".home = "/Users/${user}";

  home-manager.users."${user}" =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      home.stateVersion = lib.mkForce "25.05";

      programs.firefox.package = lib.mkForce null; # Use pre-built from homebrew
      # Required with `package = null`: the firefox module's `release` default
      # reads `cfg.package.version`, so a non-empty `languagePacks` (set in
      # home-kal.nix) would evaluate `null.version` and fail. The langpack
      # policy URLs are linux-x86_64-only anyway, so they were never right on
      # darwin; install fr/en-US from Firefox's settings if needed.
      programs.firefox.languagePacks = lib.mkForce [ ];

      home.packages =
        with pkgs;
        [
          alacritty.terminfo
          coreutils
          curl
          fd
          ffmpeg
          file
          findutils # xargs
          htop
          iftop
          inetutils
          jq
          lsof
          mosh
          mtr
          openssh
          openssl
          pass
          ripgrep
          rsync
          tcpdump
          tree
        ];

      programs.alacritty = {
        enable = true;
        settings = {
          mouse.hide_when_typing = true;
          selection.save_to_clipboard = true;
          font = {
            size = 16;
            normal = {
              family = "Inconsolata";
              style = "Regular";
            };
            bold = {
              family = "Inconsolata";
              style = "Bold";
            };
          };
          colors = {
            # let catppuccin control it with the following overrides:
            #
            # - black text on white background for max contrast;
            # - get rid of that horrible orange cursor / selection.
            primary = {
              background = "#ffffff";
              foreground = "#000000";
            };
            cursor = {
              text = "#000000";
              cursor = "#838ba7";
            };
            selection = {
              text = "#000000";
              background = "#c6d0f5";
            };
            # Catppuccin maps peach and rosewater to indexed colors 16
            # and 17; replace with Frappe Overlay1 and Frappe Text to
            # keep the cool-toned palette consistent over SSH.
            indexed_colors = [
              { index = 16; color = "#838ba7"; }
              { index = 17; color = "#ffffff"; }
            ];
          };
          keyboard.bindings = [
            # Mac os bindings, see also https://superuser.com/questions/1657097/bash-on-macos-altd-inserts-%E2%88%82-instead-of-removing-word
            { key = "Left"; mods = "Control"; chars = "\\u001bb"; }     # Alt+Left: move word backward
            { key = "Right"; mods = "Control"; chars = "\\u001bf"; }    # Alt+Right: move word forward
            { key = "B"; mods = "Alt"; chars = "\\u001bb"; }        # Alt+b: move word backward
            { key = "F"; mods = "Alt"; chars = "\\u001bf"; }        # Alt+f: move word forward
            { key = "D"; mods = "Alt"; chars = "\\u001bd"; }        # Alt+d: delete word forward
            { key = "H"; mods = "Alt"; chars = "\\u001bh"; }         # Alt+h: delete word backward
          ];
        };
      };

      programs.wezterm = {
        enable = true;
        enableBashIntegration = true;
        enableZshIntegration = true;
        extraConfig = ''
          -- `config` is a config_builder() table created by catppuccin's
          -- generated preamble in wezterm.lua (catppuccin.wezterm.apply):
          config.font = wezterm.font_with_fallback({
            { family = 'Inconsolata', weight = 'Medium' },
            'FreeMono',
          })
          config.font_size = 16
          config.scrollback_lines = 10000
          config.custom_block_glyphs = true
          config.custom_braille_glyphs = false
          config.debug_key_events = true
          config.freetype_load_target = 'HorizontalLcd'
          config.freetype_render_target = 'HorizontalLcd'
          config.stretch_fancy_tab_bar = true

          -- Light theme: black text on white background, grey cursor,
          -- light blue selection, light tab bar (Catppuccin Latte palette).
          config.colors = {
            background = '#ffffff',
            foreground = '#000000',
            cursor_bg = '#838ba7',
            cursor_fg = '#000000',
            selection_bg = '#c6d0f5',
            selection_fg = '#000000',
            -- Catppuccin maps peach and rosewater to indexed colors 16
            -- and 17; replace with Frappe Overlay1 and Frappe Text to
            -- keep the cool-toned palette consistent over SSH.
            indexed = { [16] = '#838ba7', [17] = '#ffffff' },
            tab_bar = {
              background = '#e6e9ef',
              active_tab = {
                bg_color = '#ffffff',
                fg_color = '#000000',
              },
              inactive_tab = {
                bg_color = '#e6e9ef',
                fg_color = '#6c6f85',
              },
              inactive_tab_hover = {
                bg_color = '#ccd0da',
                fg_color = '#000000',
              },
              new_tab = {
                bg_color = '#e6e9ef',
                fg_color = '#6c6f85',
              },
              new_tab_hover = {
                bg_color = '#ccd0da',
                fg_color = '#000000',
              },
            },
          }
          config.window_frame = {
            active_titlebar_bg = '#e6e9ef',
            inactive_titlebar_bg = '#e6e9ef',
            font_size = 14,
          }

          -- Konsole (KDE Plasma) keybindings:
          local act = wezterm.action
          config.keys = {
            { key = 'c', mods = 'CTRL|SHIFT', action = act.CopyTo 'Clipboard' },
            { key = 'v', mods = 'CTRL|SHIFT', action = act.PasteFrom 'Clipboard' },
            { key = 't', mods = 'CTRL|SHIFT', action = act.SpawnTab 'CurrentPaneDomain' },
            { key = 'w', mods = 'CTRL|SHIFT', action = act.CloseCurrentTab { confirm = true } },
            { key = 'n', mods = 'CTRL|SHIFT', action = act.SpawnWindow },
            { key = 'e', mods = 'CTRL|SHIFT', action = act.TogglePaneZoomState },
            { key = 'f', mods = 'CTRL|SHIFT', action = act.Search 'CurrentSelectionOrEmptyString' },
            { key = 'LeftArrow', mods = 'SHIFT', action = act.ActivateTabRelative(-1) },
            { key = 'RightArrow', mods = 'SHIFT', action = act.ActivateTabRelative(1) },
            { key = 'LeftArrow', mods = 'CTRL|SHIFT', action = act.MoveTabRelative(-1) },
            { key = 'RightArrow', mods = 'CTRL|SHIFT', action = act.MoveTabRelative(1) },
            { key = '=', mods = 'CTRL', action = act.IncreaseFontSize },
            { key = '-', mods = 'CTRL', action = act.DecreaseFontSize },
            { key = '0', mods = 'CTRL', action = act.ResetFontSize },
            { key = 'PageUp', mods = 'SHIFT', action = act.ScrollByPage(-1) },
            { key = 'PageDown', mods = 'SHIFT', action = act.ScrollByPage(1) },
            { key = 'UpArrow', mods = 'SHIFT', action = act.ScrollByLine(-1) },
            { key = 'DownArrow', mods = 'SHIFT', action = act.ScrollByLine(1) },
            -- Split panes (Konsole: Ctrl+(  /  Ctrl+) )
            { key = '(', mods = 'CTRL|SHIFT', action = act.SplitHorizontal { domain = 'CurrentPaneDomain' } },
            { key = ')', mods = 'CTRL|SHIFT', action = act.SplitVertical { domain = 'CurrentPaneDomain' } },
            -- Direct tab access (Konsole: Alt+1…9)
            { key = '1', mods = 'ALT', action = act.ActivateTab(0) },
            { key = '2', mods = 'ALT', action = act.ActivateTab(1) },
            { key = '3', mods = 'ALT', action = act.ActivateTab(2) },
            { key = '4', mods = 'ALT', action = act.ActivateTab(3) },
            { key = '5', mods = 'ALT', action = act.ActivateTab(4) },
            { key = '6', mods = 'ALT', action = act.ActivateTab(5) },
            { key = '7', mods = 'ALT', action = act.ActivateTab(6) },
            { key = '8', mods = 'ALT', action = act.ActivateTab(7) },
            { key = '9', mods = 'ALT', action = act.ActivateTab(8) },
          }

          return config
        '';
      };
      catppuccin.wezterm.apply = true;

      programs.fzf.fileWidget.command = "rg --files --follow 2>&-";

      programs.neovim.extraConfig = lib.mkAfter ''
        map <silent> <Leader>f :call GuiNewWindow({})<CR>
      '';

      services.gpg-agent.pinentry.package = pkgs.pinentry_mac;

      # `gpg-agent --supervised` (generated by home-manager) only supports
      # systemd socket activation, not launchd (GnuPG does not support darwin's
      # `launch_activate_socket`). Furthermore, a service is not needed: the
      # shell integration from `services.gpg-agent` already auto-starts the
      # agent via `gpg-connect-agent` on first shell init. In `home-kal.nix` we
      # set `services.gpg-agent.enable = true` to generate the config file and
      # so we disable the launchd agent it configures here:
      launchd.agents.gpg-agent.enable = lib.mkForce false;

      programs.zsh.initContent = lib.mkAfter ''
        for dir in "$MY_TMP" "$MY_BUILD" "$SHARED_CLAUDE_TMP"; do
          install -d -m 700 -o "$USER" -g "$(id -g)" "$dir"
        done

        # TODO: add an option to forget the selection:
        clippy() { pbcopy "$@" }
      '';

      programs.zsh.profileExtra = ''
        export HOMEBREW_PREFIX="/opt/homebrew";
        export HOMEBREW_CELLAR="/opt/homebrew/Cellar";
        export HOMEBREW_REPOSITORY="/opt/homebrew";
        fpath[1,0]="/opt/homebrew/share/zsh/site-functions";
        eval "$(/usr/bin/env PATH_HELPER_ROOT="/opt/homebrew" /usr/libexec/path_helper -s)"
        [ -z "''${MANPATH-}" ] || export MANPATH=":''${MANPATH#:}";
        export INFOPATH="/opt/homebrew/share/info:''${INFOPATH:-}";
      '';
    };
}
