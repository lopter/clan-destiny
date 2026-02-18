{ config, lib, ... }:
let
  inherit (config.lib.clan-destiny) usergroups;

  familyUserNames = builtins.attrNames usergroups.familyUsers;
in
{
  clan-destiny = {
    typed-tags.interfacesByRole = {
      lan = [ "end0" ];
      tailnet-lopter-github = [ config.services.tailscale.interfaceName ];
    };
    usergroups.createNormalUsers = familyUserNames;
  };

  services.tailscale.enable = true;
}
