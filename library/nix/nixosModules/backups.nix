{
  self,
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.networking) hostName;
  inherit (config.lib.clan-destiny) ports;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  # The SSH domain backup hosts live under. Promote to an option only if a
  # second domain ever appears (§5.1, §5.6).
  sshDomain = "kalessin.fr";

  vaultFqdn = self.inputs.destiny-config.lib.vault.fqdn;
in
{
  options.clan-destiny.backups =
    with lib;
    with types;
    {
      jobsByName = mkOption {
        description = ''
          The list of backup jobs, the name of each backup job is used to look up
          public and private keys used with rsync jobs.
        '';
        default = { };
        type = attrsOf (submodule {
          options = {
            type = mkOption {
              description = "The backup method used by this job.";
              type = enum [
                "restic-b2"
                "rsync"
              ];
            };
            direction = mkOption {
              description = ''
                Whether this backup is pushed or pulled from `localHost`. For
                `restic-b2` jobs only `push` is supported.
              '';
              type = enum [
                "push"
                "pull"
              ];
            };
            localHost = mkOption {
              description = "The FQDN of the local host";
              type = nonEmptyStr;
            };
            localPath = mkOption {
              description = ''
                When `direction` is `pull` then this is the path where to store
                the backup at, otherwise it is the path to backup and send to
                `remoteHost`.
              '';
              type = path;
            };
            remoteHost = mkOption {
              description = ''
                The FQDN of the remote host. This is only valid for `rsync` jobs.
              '';
              type = nullOr nonEmptyStr;
              default = null;
            };
            remoteEndpoint = mkOption {
              description = ''
                Optional SSH connection host for an rsync job; when null, ssh
                dials `remoteHost`. Used to reach a peer over a direct route
                (e.g. a `v6.clan-destiny.net` name) while `remoteHost` stays the
                `.kalessin.fr` authz identity.
              '';
              type = nullOr str;
              default = null;
            };
            remotePath = mkOption {
              description = ''
                When `direction` is `pull` then this is the path to backup on
                `remoteHost` otherwise this is the path where to store the
                backup at on `remoteHost`. This only valid for `rsync` jobs.
              '';
              type = nullOr nonEmptyStr;
              default = null;
            };
            oneFileSystem = mkOption {
              description = ''
                Do not cross filesystem boundaries, this is option is not honored
                and is always true with `rsync` jobs.
              '';
              type = bool;
              default = true;
            };
            retention = mkOption {
              description = ''
                How long to keep backup history for. This only used with
                `restic-b2` jobs. `rsync` jobs do not keep different versions.

                Retention is applied when a new backup is sucessfully made, that
                is, the last backups are kept indefinitely when no new backups
                are being made.
              '';
              type = nullOr nonEmptyStr;
              default = null;
            };
            preDumpCommand = mkOption {
              description = ''
                Absolute path to a program run on `localHost` before a dump, after
                the backup filesystem is confirmed mounted. Its stdout, if
                non-empty, replaces the path that gets dumped (it must resolve
                under `localPath` or the job's temporary directory). Hooks are
                ONLY honored on push jobs.
              '';
              type = nullOr path;
              default = null;
            };
            postDumpCommand = mkOption {
              description = ''
                Absolute path to a program run on `localHost` after a dump. It
                receives the run status in the `CLAN_DESTINY_BACKUPS_RUN_STATUS`
                environment variable. Hooks are ONLY honored on push jobs.
              '';
              type = nullOr path;
              default = null;
            };
            preRestoreCommand = mkOption {
              description = ''
                Absolute path to a program run on `localHost` before a restore,
                after the backup filesystem is confirmed mounted. Hooks are ONLY
                honored on push jobs.
              '';
              type = nullOr path;
              default = null;
            };
            postRestoreCommand = mkOption {
              description = ''
                Absolute path to a program run on `localHost` after a restore. It
                receives the run status in the `CLAN_DESTINY_BACKUPS_RUN_STATUS`
                environment variable. It can re-apply a restored artefact (for
                instance feeding it back into a database). Hooks are ONLY honored
                on push jobs.
              '';
              type = nullOr path;
              default = null;
            };
          };
        });
      };
      restic = {
        cacheDir = mkOption {
          description = ''
            Path to a cache directory that can be used by restic.
          '';
          type = path;
        };
        b2 = {
          bucket = mkOption {
            description = "B2 bucket where backups are stored.";
            type = nonEmptyStr;
          };
        };
      };
    };

  config =
    let
      cfg = config.clan-destiny.backups;
      vars = config.clan.core.vars.generators.clan-destiny-backups;
      commonVars = config.clan.core.vars.generators.clan-destiny-backups-common;
      caVars = config.clan.core.vars.generators.clan-destiny-backups-ca;
      vaultCommonVars = config.clan.core.vars.generators.clan-destiny-vault-common;

      fqdn = with config.networking; "${hostName}.${domain}";
      isLocalJob = details: details.localHost == fqdn;
      localJobsByName = lib.filterAttrs (_jobName: isLocalJob) cfg.jobsByName;
      isB2Job = details: details.type == "restic-b2";
      hasB2Jobs = builtins.any isB2Job (builtins.attrValues localJobsByName);

      isRsyncJob = details: details.type == "rsync";
      # This host drives the job (it is the rsync client / SSH client).
      isRsyncClient = details: isRsyncJob details && details.localHost == fqdn;
      # This host serves the job (it is the rsync server running `sshd-agent`).
      isBackupServer = lib.any (details: isRsyncJob details && details.remoteHost == fqdn) (
        builtins.attrValues cfg.jobsByName
      );
      participatesInRsync = lib.any isRsyncClient (builtins.attrValues cfg.jobsByName) || isBackupServer;

      # The ed25519 host key doubles as this host's authenticated identity
      # (§0.2): the client signs THIS public key into its user cert via the CA.
      # Source both halves from the clan-core sshd service's `openssh` vars
      # generator, which is what deploys them. The private key is a secret file
      # at /run/secrets/...; the public key is a SEPARATE non-secret var whose
      # path is an in-repo /nix/store path -- it is NOT `<private>.pub` on disk,
      # so we must read the .pub var's own .path rather than append ".pub".
      opensshHostKeyVars = config.clan.core.vars.generators.openssh;
      ed25519PrivateKeyPath = opensshHostKeyVars.files."ssh.id_ed25519".path;
      ed25519PublicKeyPath = opensshHostKeyVars.files."ssh.id_ed25519.pub".path;

      # The inverse of the SSH known-hosts map: the base64 body of each host's
      # ed25519 public key -> its fqdn. `sshd-agent` turns a presented
      # certificate's embedded host key into the caller's fqdn with this (§5.6).
      knownHostsDetails = config.clan-destiny.typed-tags.knownHosts;
      # "ssh-ed25519 AAAA... comment" -> "AAAA..." (the wire-format body).
      keyBody = details: lib.elemAt (lib.splitString " " details.sshPubKey) 1;
      backupsKnownHosts =
        let
          hasKalessinFqdn =
            _host: details:
            details.sshPubKey != null && lib.any (lib.hasSuffix ".${sshDomain}") details.hostNames;
          toEntry = host: details: lib.nameValuePair (keyBody details) "${host}.${sshDomain}";
        in
        lib.pipe knownHostsDetails [
          (lib.filterAttrs hasKalessinFqdn)
          (lib.mapAttrs' toEntry)
        ];
    in
    lib.mkMerge [
      {
        # The hooks-push-only rule is enforced by the Python validator
        # (validate_job_requirements) both at build time, via the JSON
        # derivation's checkPhase running `clan-destiny-backups
        # validate-config`, and at runtime — so it is not mirrored here.
        # validate-config is the single source of truth for job-config rules;
        # only genuinely Nix-level invariants the Python side cannot see live
        # as assertions below.
        assertions = [
          {
            assertion =
              let
                bodies = map keyBody (lib.filter (d: d.sshPubKey != null) (builtins.attrValues knownHostsDetails));
              in
              lib.length bodies == lib.length (lib.unique bodies);
            message = "clan-destiny.backups: two knownHosts share the same SSH public key.";
          }
        ];

        environment.etc."clan-destiny-backups.json".source = pkgs.writeTextFile {
          name = "clan-destiny-backups.json";
          text =
            let
              hydrateWithVarsPaths =
                jobName: details:
                details
                // (lib.optionalAttrs (isB2Job details) {
                  passwordPath = vars.files."${jobName}-password".path;
                });
              jobsWithSecrets = builtins.mapAttrs hydrateWithVarsPaths localJobsByName;
              jobsByName = cfg.jobsByName // jobsWithSecrets;
              resticDetails = lib.optionalAttrs hasB2Jobs {
                restic.cacheDir = cfg.restic.cacheDir;
                restic.b2.bucket = cfg.restic.b2.bucket;
                restic.b2.keyIdPath = vars.files."restic-b2-key-id".path;
                restic.b2.applicationKeyPath = vars.files."restic-b2-application-key".path;
              };
              sshDetails = lib.optionalAttrs participatesInRsync {
                ssh = {
                  publicKeyPath = ed25519PublicKeyPath;
                  privateKeyPath = ed25519PrivateKeyPath;
                  knownHosts = backupsKnownHosts;
                  ca = {
                    addr = "https://${vaultFqdn}:${toString ports.vault}";
                    roleIdPath = commonVars.files.vaultRoleId.path;
                    secretIdPath = commonVars.files.vaultSecretId.path;
                    authApprolePath = "approle";
                    tlsCaCert = vaultCommonVars.files.tlsCaCert.path;
                    enginePath = "ssh-backups-ca";
                    signerRole = "sshd-agent";
                    publicKeyPath = caVars.files."ssh-public-key".path;
                  };
                };
              };
            in
            builtins.toJSON (
              {
                inherit fqdn jobsByName;
              }
              // resticDetails
              // sshDetails
            );
          checkPhase = ''
            ${destiny-core'.backups}/bin/clan-destiny-backups \
              --config-path "$out" \
              validate-config \
              --ignore-missing-paths
          '';
        };
        environment.systemPackages = [ destiny-core'.backups ];
        systemd.tmpfiles.rules = [
          "d ${cfg.restic.cacheDir} 0700 root root - -"
        ];
      }

      (lib.mkIf (builtins.length (builtins.attrNames localJobsByName) > 0) {
        clan.core.vars.generators.clan-destiny-backups =
          let
            mkJobSecrets =
              jobName: details:
              lib.optionalAttrs (isB2Job details) {
                prompts."${jobName}-password".persist = true;
              };
            jobSecrets = lib.pipe localJobsByName [
              (builtins.mapAttrs mkJobSecrets)
              builtins.attrValues
              (builtins.filter (details: details != { }))
            ];
            resticDetails = lib.optionalAttrs hasB2Jobs {
              prompts."restic-b2-key-id" = {
                persist = true;
                description = "Key ID to access the B2 api";
              };
              prompts."restic-b2-application-key" = {
                persist = true;
                description = "Application key to access the B2 api";
              };
            };
          in
          builtins.foldl' lib.recursiveUpdate { } (jobSecrets ++ [ resticDetails ]);
        systemd.timers."clan-destiny-backups" = {
          description = "Start clan-destiny-backups.service regularly";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnActiveSec = "12h";
            OnUnitActiveSec = "1d";
            Unit = "clan-destiny-backups.service";
          };
        };
        systemd.services."clan-destiny-backups" = {
          description = "Run local backup jobs defined in the config.";
          path = [ destiny-core'.backups ];
          onFailure = [ "clan-destiny-backups-notify-fail.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${destiny-core'.backups}/bin/clan-destiny-backups dump";
            Nice = 10;
            IOSchedulingPriority = 7;
          };
        };
        systemd.services."clan-destiny-backups-notify-fail" = {
          description = "Send an email to root when the backups fail to run.";
          path = with pkgs; [ mailutils ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writeShellScript "clan-destiny-backups-notify-fail" ''
              mail -s 'clan-destiny-backups-dump failed to run on ${hostName}' root <<EOF
              systemctl status clan-destiny-backups.service:

              $(systemctl status clan-destiny-backups.service)

              --
              clan-destiny-backups-notify-fail running on ${hostName}
              EOF
            '';
          };
        };
      })

      # On every host that participates in any rsync job (client or server),
      # declare the two shared generators so the `ssh.ca` paths always resolve
      # (§5.4, §5.5). The AppRole creds can only obtain a `sshd-agent`-locked
      # cert (§6.4), so deploying them to a pure server grants no new power.
      (lib.mkIf participatesInRsync {
        # An rsync participant needs the OpenBao TLS CA cert: its ssh_ca client
        # verifies OpenBao's TLS when signing certs, and the emitted `ssh.ca`
        # block reads the `clan-destiny-vault-common` generator
        # (vaultCommonVars.files.tlsCaCert) for it. That generator is declared
        # only when the vault client is enabled, so enable it here to make the
        # backups module self-sufficient. This is a normal-priority assignment
        # (not mkDefault) so it overrides certbot-vault-agent.nix's
        # `mkDefault false`; it still merges harmlessly with a host that
        # explicitly enables the vault client (e.g. ashpool) and only errors if
        # a host explicitly DISABLES it while participating in rsync, which is a
        # genuine misconfiguration. (Safe vs the vault.nix snapshooter
        # assertion, which only fires when vault-snapshooter is enabled.)
        clan-destiny.vault-client.enable = true;

        clan.core.vars.generators.clan-destiny-backups-common = {
          share = true;
          prompts.vaultRoleId = {
            persist = true;
            type = "hidden";
            description = "The OpenBao Role ID for the shared `backups` AppRole.";
          };
          prompts.vaultSecretId = {
            persist = true;
            type = "hidden";
            description = "The OpenBao Secret ID for the shared `backups` AppRole.";
          };
        };
        clan.core.vars.generators.clan-destiny-backups-ca = {
          share = true;
          files."ssh-public-key".secret = false;
          prompts."ssh-public-key" = {
            persist = true;
            type = "multiline";
            description = "The backups SSH CA public key (TrustedUserCAKeys).";
          };
        };
      })

      # Server-side trust: accept certs signed by the backups CA and expose the
      # presented certificate to `sshd-agent` via the SSH_USER_AUTH file (§5.7).
      (lib.mkIf isBackupServer {
        assertions = [
          {
            assertion = config.services.openssh.settings.PermitRootLogin or "yes" != "no";
            message = ''
              clan-destiny.backups: this host is an rsync remoteHost; sshd must allow
              certificate root logins (PermitRootLogin must not be "no").
            '';
          }
        ];
        services.openssh.settings.ExposeAuthInfo = true;
        services.openssh.settings.TrustedUserCAKeys = caVars.files."ssh-public-key".path;
      })
    ];
}
