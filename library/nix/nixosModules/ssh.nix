# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Configure OpenSSH with mosh and allow machines to pull from
# gitolite.kalessin.fr
{ config, lib, ... }:
let
  cfg = config.clan-destiny.ssh;
in
{
  options.clan-destiny.ssh = with lib; {
    moshPortsRange = mkOption {
      type = types.attrsOf types.port;
      description = "The UDP port range to open for mosh";
      default = {
        from = 60000;
        to = 61000;
      };
    };
  };

  config = {
    services.openssh.enable = true;
    services.openssh.knownHosts =
      let
        cleanAttrs = (
          _: details: {
            inherit (details) hostNames;
            publicKey = details.sshPubKey;
          }
        );
      in
      lib.pipe config.clan-destiny.typed-tags.knownHosts [
        # Filter hosts without ssh details since knownHosts isn't specific to ssh:
        (lib.filterAttrs (_: details: details.sshPubKey != null))
        (builtins.mapAttrs cleanAttrs)
      ];
    services.openssh.settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "yes";
    };
    programs.ssh.extraConfig = lib.mkMerge [
      ''
        Host gitolite.kalessin.fr
            User gitolite
      ''
      # Guarded on `config ? clan` so this module still evaluates on the
      # hand-built rescue/installer images, which are assembled outside the clan
      # and therefore have no `config.clan.core.vars`.
      (lib.optionalString (config ? clan) (
        let
          hostKey = config.clan.core.vars.generators.openssh.files."ssh.id_ed25519".path;
        in
        ''
          Match host gitolite.kalessin.fr localuser root
              IdentityFile ${hostKey}
              IdentitiesOnly yes
        ''
      ))
    ];
    networking.firewall.allowedUDPPortRanges = [ cfg.moshPortsRange ];
    programs.mosh.enable = true;
  };
}
