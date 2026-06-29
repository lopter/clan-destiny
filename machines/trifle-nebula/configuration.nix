{
  self,
  pkgs,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  enableSecureBoot = true;
in
{
  imports = [
    self.nixosModules.home-kal
    self.nixosModules.home-kal-linux
  ];

  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = !enableSecureBoot;
  boot.lanzaboote.enable = enableSecureBoot;
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  clan-destiny = {
    nix-sandbox-ld.enable = false;
    usergroups.createNormalUsers = [ "kal" ];
    remote-builder-server = {
      enable = true;
      clients = [
        "genie"
      ];
    };
  };

  environment.systemPackages = [
    self.inputs.nix-auth.packages.${system}.default
  ];

  services = {
    tailscale = {
      enable = true;
      extraSetFlags = [
        "--accept-routes"
      ];
    };
    fwupd.enable = true;
  };
}
