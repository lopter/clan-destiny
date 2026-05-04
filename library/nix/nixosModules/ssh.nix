# Configure OpenSSH with mosh.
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
    networking.firewall.allowedUDPPortRanges = [ cfg.moshPortsRange ];
    programs.mosh.enable = true;
  };
}
