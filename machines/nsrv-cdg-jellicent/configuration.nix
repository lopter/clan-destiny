{ lib, self, ... }:
let
  inherit (self.inputs) nixos-hardware;
in
{
  imports = [
    nixos-hardware.nixosModules.aoostar-r1-n100

    ./clan-test.nix
    ./etke-cc.nix
  ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  clan-destiny = {
    nginx.nixos-proxy-cache.enable = true;
  };

  networking.useDHCP = true;

  # The etke-cc backup pushes over rsync to nsrv-sfo-ashpool. Its .kalessin.fr
  # name routes over Tailscale; redirect the *connection* to the direct public
  # IPv6 link while keeping the .kalessin.fr identity (the backups sshd-agent
  # authz on ashpool asserts the job's remoteHost == its .kalessin.fr fqdn, and
  # the caller identity is the .kalessin.fr fqdn, so the identities must stay
  # .kalessin.fr). No HostKeyAlias is set, so OpenSSH keys the host key under
  # the HostName (`man ssh_config`: HostName is "the real host name", and
  # HostKeyAlias is what would override the host-key lookup name) — the v6 name
  # therefore carries the host key in ssh_known_hosts (added to ashpool's
  # knownHosts entry in destiny-config). This applies system-wide, i.e. to
  # root, which is who runs `clan-destiny-backups dump`.
  programs.ssh.extraConfig = ''
    Host nsrv-sfo-ashpool.kalessin.fr
        HostName nsrv-sfo-ashpool.v6.clan-destiny.net
        AddressFamily inet6
  '';

  nixpkgs.hostPlatform = lib.mkForce "x86_64-linux";

  services = {
    tailscale.enable = true;
  };

}
