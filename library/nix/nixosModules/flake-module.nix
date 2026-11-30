# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ ... }:
{
  flake.darwinModules = {
    fonts = ./fonts.nix;
    home-kal = ./home-kal.nix;
    home-kal-darwin = ./home-kal-darwin.nix;
    nix-settings = ./nix-settings.nix;
    nixpkgs = ./nixpkgs.nix;
    syncthing-users-vars = ./syncthing-users-vars.nix;
    typed-tags = ./typed-tags.nix;
  };
  flake.nixosModules = {
    acl-watcher = ./acl-watcher.nix;
    ai-agents-ssh-ca = ./ai-agents-ssh-ca.nix;
    andon = ./andon.nix;
    anki-sync-server = ./anki-sync-server.nix;
    avahi = ./avahi.nix;
    backups = ./backups.nix;
    base-pkgs = ./base-pkgs.nix;
    battery-charge-limit = ./battery-charge-limit.nix;
    certbot-vault = ./certbot-vault.nix;
    certbot-vault-agent = ./certbot-vault-agent.nix;
    # The continuous integration modules, in `ci/`. The flat attribute set
    # keeps the `ci-` prefix in the names. A registration does not import a
    # module: also add each one to the imports of `shared.nix`.
    ci-buildbot-master = ./ci/buildbot-master.nix;
    ci-buildbot-worker = ./ci/buildbot-worker.nix;
    ci-clan-evaluator = ./ci/clan-evaluator.nix;
    ci-clan-signer = ./ci/clan-signer.nix;
    ci-clan-signer-store = ./ci/clan-signer-store.nix;
    ci-deploy-agent = ./ci/deploy-agent.nix;
    ci-deploy-keys = ./ci/deploy-keys.nix;
    ci-git-credential = ./ci/git-credential.nix;
    ci-gitolite-hook = ./ci/gitolite-hook.nix;
    ci-harmonia = ./ci/harmonia.nix;
    ci-ownership-assertions = ./ci/ownership-assertions.nix;
    containers = ./containers.nix;
    etke-cc = ./etke-cc.nix;
    fonts = ./fonts.nix;
    fsflip = ./fsflip.nix;
    gaming = ./gaming.nix;
    hass-pam-authenticate = ./hass-pam-authenticate.nix;
    home-kal = ./home-kal.nix;
    home-kal-darwin = ./home-kal-darwin.nix;
    home-kal-linux = ./home-kal-linux.nix;
    kde = ./kde.nix;
    lanzaboote = ./lanzaboote.nix;
    lightsd = ./lightsd.nix;
    load-zfs-keys = ./load-zfs-keys.nix;
    linux = ./linux.nix;
    monfree = ./monfree.nix;
    nginx = ./nginx;
    nginx-nixos-proxy-cache = ./nginx-nixos-proxy-cache.nix;
    nix-grpc-store = ./nix-grpc-store.nix;
    nix-sandbox-ld = ./nix-sandbox-ld.nix;
    nix-settings = ./nix-settings.nix;
    nixpkgs = ./nixpkgs.nix;
    pam = ./pam.nix;
    pihole-ftl = ./pihole-ftl.nix;
    postfix-relay = ./postfix-relay.nix;
    postgresql = ./postgresql;
    print-server = ./print-server.nix;
    print-vm = ./print-vm.nix;
    rasdaemon = ./rasdaemon.nix;
    saned = ./saned.nix;
    shared = ./shared.nix;
    sleep-inhibitors = ./sleep-inhibitors.nix;
    smartd = ./smartd.nix;
    ssh = ./ssh.nix;
    starrs-gate = ./starrs-gate.nix;
    syncthing = ./syncthing.nix;
    syncthing-users-vars = ./syncthing-users-vars.nix;
    typed-tags = ./typed-tags.nix;
    udm-reconcile = ./udm-reconcile.nix;
    unbound = ./unbound.nix;
    usergroups = ./usergroups.nix;
    vault = ./vault.nix;
  };
}
