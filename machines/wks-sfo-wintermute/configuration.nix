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
  };

  networking.hostId = "edc840e0";

  services = {
    tailscale.enable = true;
    fwupd.enable = true;
  };
}
