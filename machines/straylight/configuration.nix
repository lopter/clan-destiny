{
  config,
  self,
  ...
}:
{
  imports = [
    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  clan-destiny = {
    # Workaround any breakage of libreoffice on aarch64-linux:
    nixpkgs.stable.packages = with config.clan-destiny.nixpkgs.stable.pkgs; {
      libreoffice-qt = libreoffice-qt-fresh;
      unoconv = unoconv;
    };
    usergroups.createNormalUsers = [ "kal" ];
    vault-client.enable = true;
  };

  home-manager.users.kal.clan-destiny.fixedWidthFontSize = 14;

  networking.hostId = "e6659b30";

  services = {
    tailscale.enable = true;
  };
}
