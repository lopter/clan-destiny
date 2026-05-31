{
  self,
  ...
}:
let
  inherit (self.inputs) destiny-config;

  enableSecureBoot = false;

  familyUserNames = builtins.attrNames destiny-config.lib.usergroups.familyUsers;
in
{
  imports = [
    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
    self.nixosModules.gaming
    self.nixosModules.game-streaming
  ];

  # boot.kernelPackages = pkgs.linuxPackages_zen;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = !enableSecureBoot;
  boot.lanzaboote.enable = enableSecureBoot;
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  clan-destiny = {
    usergroups.createNormalUsers = familyUserNames;
    vault-client.enable = true;
    remote-builder-server = {
      enable = true;
      clients = [
        "genie"
        "lady-3jane"
      ];
    };
    gaming = {
      enable = true;
      users = [ "kal" ];
    };
    gameStreaming = {
      enable = true;
      # lady-3jane on the LAN (knownHosts.nix). Add its Tailscale address +
      # tailscale0 for streaming off-LAN over Tailscale.
      allowedClients = [ "192.168.0.10" ];
    };
  };

  networking.hostId = "edc840e0";

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
