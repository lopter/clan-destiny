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
    brews = [
      {
        name = "LizardByte/homebrew/sunshine";
        start_service = true;
        restart_service = "changed";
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

      programs.fzf.fileWidgetCommand = "rg --files --follow 2>&-";

      programs.neovim.extraConfig = lib.mkAfter ''
        map <silent> <Leader>f :call GuiNewWindow({})<CR>
      '';

      services.gpg-agent = {
        extraConfig = ''
          pinentry-program ${pkgs.pinentry_mac}/Applications/pinentry-mac.app/Contents/MacOS/pinentry-mac
        '';
      };

      programs.zsh.initContent = lib.mkAfter ''
        PROMPT=$'genie:%j:%{\e[0;32m%}%~%{\e[0m%}%(?.%#.%{\e[1;34m%}%#%{\e[0m%}) '

        install -d -m 700 -o "$USER" -g "$(id -g)" "$MY_TMP"
        install -d -m 700 -o "$USER" -g "$(id -g)" "$MY_BUILD"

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
