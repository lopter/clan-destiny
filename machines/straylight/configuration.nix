{
  config,
  self,
  ...
}:
let
  inherit (config.clan-destiny.typed-tags) knownHosts;
in
{
  imports = [
    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  clan-destiny = {
    usergroups.createNormalUsers = [ "kal" ];
    vault-client.enable = true;
    remote-builder-client = {
      enable = true;
      servers = {
        wks-sfo-wintermute = {
          sshHostname = knownHosts.wks-sfo-wintermute.endPoint;
          systems = [ "x86_64-linux" ];
          supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
          maxJobs = 32;
        };
      };
    };
  };

  home-manager.users.kal.clan-destiny.fixedWidthFontSize = 14;

  networking.hostId = "e6659b30";

  services = {
    tailscale.enable = true;
  };
}
