# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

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
  # second domain ever appears (AR-1§5.1, AR-1§5.6).
  # See also library/nix/backups.nix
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
                "zfs"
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

                For `rsync`/`restic-b2` jobs this is an absolute filesystem path;
                for `zfs` jobs it is a ZFS dataset name (`pool/path/leaf`, no
                leading `/`). The path-vs-dataset rule per job type is enforced by
                the Python `validate-config` `checkPhase`, the single source of
                truth — the option type stays permissive (`either path str`) so
                both a `types.path` literal and a dataset string are accepted.
              '';
              type = either path str;
            };
            remoteHost = mkOption {
              description = ''
                The FQDN of the remote host. This is valid for `rsync` and `zfs`
                jobs.
              '';
              type = nullOr nonEmptyStr;
              default = null;
            };
            remoteEndpoint = mkOption {
              description = ''
                Optional SSH connection host for an rsync or zfs job; when null,
                ssh dials `remoteHost`. Used to reach a peer over a direct route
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
                backup at on `remoteHost`. This is valid for `rsync` and `zfs`
                jobs; for `zfs` jobs it is a ZFS dataset name (`pool/path/leaf`),
                not a filesystem path.
              '';
              type = nullOr nonEmptyStr;
              default = null;
            };
            oneFileSystem = mkOption {
              description = ''
                Do not cross filesystem boundaries, this is option is not honored
                and is always true with `rsync` jobs. It is also ignored for
                `zfs` jobs (a `zfs send` is per-dataset by nature).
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
            zfsRawSend = mkOption {
              description = ''
                Use a raw `zfs send -w` for this job, so the backup target stores
                encrypted blocks and never needs the dataset key. Only valid for
                `zfs` jobs. Raw incrementals must chain from a raw source.
              '';
              type = bool;
              default = false;
            };
            zfsRetention = mkOption {
              description = ''
                Grandfather-Father-Son retention for this `zfs` job: how many
                recent, daily, weekly, monthly, and yearly sync snapshots to keep
                on the backup dataset after a successful dump. Count-based, so it
                needs no clock. Omit (null) to keep every snapshot. Only valid for
                `zfs` jobs.
              '';
              type = nullOr (submodule {
                options = {
                  keepLast = mkOption {
                    type = int;
                    default = 0;
                  };
                  keepDaily = mkOption {
                    type = int;
                    default = 0;
                  };
                  keepWeekly = mkOption {
                    type = int;
                    default = 0;
                  };
                  keepMonthly = mkOption {
                    type = int;
                    default = 0;
                  };
                  keepYearly = mkOption {
                    type = int;
                    default = 0;
                  };
                };
              });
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
      zfs.syncSnapPrefix = mkOption {
        description = ''
          Prefix of the tool's own ZFS sync snapshots (fleet-wide). Scopes which
          snapshots retention may prune and what the client creates. It is global
          (not per-job) because it is the tool's fleet-wide identity. The Python
          `validate-config` is the source of truth for the allowed charset.
        '';
        type = str;
        default = "clan-destiny-backups:";
      };
      package = mkOption {
        type = package;
        default =
          # `boot.supportedFilesystems` reads back as an attrset of bools (the
          # listOf-str form is coerced away on read), so test the attribute --
          # do NOT `lib.elem "zfs"` it (that throws on the `{ }`/non-zfs hosts
          # this default is meant to handle). A ZFS host auto-gets `useZfs =
          # true` and the `zfs` CLI on PATH for the agent's `os.execvp("zfs",
          # ...)`; Btrfs/ext4/IoT hosts auto-get a buildable, `zfs`-free package.
          let
            hostHasZfs = config.boot.supportedFilesystems.zfs or false;
          in
          destiny-core'.backups.override { useZfs = hostHasZfs; };
        defaultText = literalMD "the backups package, `zfs` on PATH iff the host has ZFS";
        description = "The clan-destiny-backups package (override to toggle ZFS support).";
      };
      jobTimeoutSec = mkOption {
        description = ''
          Per-job wall-clock timeout, in seconds, for a single backup job. It is
          exported to the orchestrator as `CLAN_DESTINY_BACKUPS_JOB_TIMEOUT_S`
          AND is what the dump unit's `TimeoutStartSec` is derived strictly
          greater than (sized for this host's local jobs running sequentially).
          Rendering both from this one option keeps Nix the single source of
          truth so the unit timeout can never drop below the per-job timeout: a
          per-job alarm always fires first (one job fails, the loop continues),
          while a genuinely hung whole-run is still reaped by systemd. Size it to
          the longest expected single transfer plus margin.
        '';
        type = ints.positive;
        default = 6 * 60 * 60; # 6h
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

      # rsync and zfs both ride the same SSH transport (cert, generators, CA
      # trust), so the participation predicates count both.
      isSshTransportJob = details: details.type == "rsync" || details.type == "zfs";
      # This host drives the job (it is the SSH client).
      isSshClient = details: isSshTransportJob details && details.localHost == fqdn;
      # This host serves the job (it runs `sshd-agent`).
      isBackupServer = lib.any (details: isSshTransportJob details && details.remoteHost == fqdn) (
        builtins.attrValues cfg.jobsByName
      );
      participatesInSshTransport =
        lib.any isSshClient (builtins.attrValues cfg.jobsByName) || isBackupServer;

      # The ed25519 host key doubles as this host's authenticated identity
      # (AR-1§0.2): the client signs THIS public key into its user cert via the CA.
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
      # certificate's embedded host key into the caller's fqdn with this (AR-1§5.6).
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
              # restore-pull is unsupported (a zfs pull job backs up but cannot
              # be restored through this tool); warn at eval time, mirroring the
              # Python validator. `lib.warn` only fires when its wrapped value is
              # FORCED, so fold the warnings into the `jobsByName` attrset that
              # `builtins.toJSON` is guaranteed to force below -- not an unused
              # let-binding.
              warnZfsPull =
                jobs:
                let
                  bad = lib.filterAttrs (_: d: d.type == "zfs" && d.direction == "pull") jobs;
                in
                lib.foldl' (
                  acc: n:
                  lib.warn
                    # parens are load-bearing: function application binds tighter
                    # than `+`, so an unparenthesized `lib.warn "a" + "b" acc`
                    # mis-parses.
                    (
                      "clan-destiny.backups: zfs pull job '${n}': restore is unsupported "
                      + "(restore-pull); back up only"
                    )
                    acc
                ) jobs (lib.attrNames bad);
              # Render only the jobs this host participates in: the tool only
              # requires a job to be present on its two ends (sshd-agent looks
              # the job up by name in the local config and pins its
              # remotePath), and sender-only fields (localPath, hooks) need
              # not resolve on any other host. The participation predicates
              # and generators above stay computed over the full option so a
              # pure server keeps its ssh block and CA trust.
              isParticipant = details: isLocalJob details || details.remoteHost == fqdn;
              renderedJobs = lib.filterAttrs (_jobName: isParticipant) cfg.jobsByName;
              jobsByName = warnZfsPull (renderedJobs // jobsWithSecrets);
              resticDetails = lib.optionalAttrs hasB2Jobs {
                restic.cacheDir = cfg.restic.cacheDir;
                restic.b2.bucket = cfg.restic.b2.bucket;
                restic.b2.keyIdPath = vars.files."restic-b2-key-id".path;
                restic.b2.applicationKeyPath = vars.files."restic-b2-application-key".path;
              };
              sshDetails = lib.optionalAttrs participatesInSshTransport {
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
                # Global ZFS settings (fleet-wide). Rendered unconditionally: the
                # value always resolves and the Python `ZfsSettings` default
                # accepts it whether or not any zfs job exists yet.
                zfs.syncSnapPrefix = cfg.zfs.syncSnapPrefix;
              }
              // resticDetails
              // sshDetails
            );
          checkPhase = ''
            ${cfg.package}/bin/clan-destiny-backups \
              --config-path "$out" \
              validate-config \
              --ignore-missing-paths
          '';
        };
        environment.systemPackages = [ cfg.package ];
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
          # `OnCalendar` (a wall-clock schedule) rather than `OnUnitActiveSec`,
          # whose "last active" reference is fragile for a `oneshot` that never
          # enters the active state. `Persistent` catches up a run missed while
          # the host was off; `RandomizedDelaySec` spreads fleet load.
          timerConfig = {
            OnCalendar = "daily";
            RandomizedDelaySec = "1h";
            Persistent = true;
            Unit = "clan-destiny-backups.service";
          };
        };
        systemd.services."clan-destiny-backups" = {
          description = "Run local backup jobs defined in the config.";
          path = [ cfg.package ];
          onFailure = [ "clan-destiny-backups-notify-fail.service" ];
          # Pin the orchestrator's per-job wall-clock timeout from Nix rather than
          # letting it fall back to the tool's built-in default, so it cannot
          # drift above the unit `TimeoutStartSec` below and invert the AR-2§2.9
          # per-job isolation (where one job's alarm fires, that job fails, and
          # the loop continues with the rest).
          environment = {
            CLAN_DESTINY_BACKUPS_JOB_TIMEOUT_S = toString cfg.jobTimeoutSec;
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${cfg.package}/bin/clan-destiny-backups dump";
            # A `Type=oneshot` service defaults to `TimeoutStartSec=infinity`, so
            # a genuinely hung run (a stalled transfer the SSH ServerAlive* guards
            # somehow outlive, a wedged `zfs`) would never be killed and would
            # silently block the schedule. Bound it -- but STRICTLY ABOVE the
            # per-job timeout, sized for this host's local jobs running
            # SEQUENTIALLY (perJob * nLocalJobs + 1h margin) -- so systemd reaps a
            # hung whole-run (firing the `onFailure` notify-fail email) without
            # ever pre-empting a single job's own alarm. `KillMode=control-group`
            # (the default) reaps the backgrounded ControlMaster `ssh` with the
            # unit.
            TimeoutStartSec = cfg.jobTimeoutSec * builtins.length (builtins.attrNames localJobsByName) + 3600;
            KillMode = "control-group";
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

      # On every host that participates in any SSH-transport job (rsync or zfs,
      # as client or server), declare the two shared generators so the `ssh.ca`
      # paths always resolve (AR-1§5.4, AR-1§5.5). The AppRole creds can only obtain a
      # `sshd-agent`-locked cert (AR-1§6.4), so deploying them to a pure server
      # grants no new power.
      (lib.mkIf participatesInSshTransport {
        # An SSH-transport participant needs the OpenBao TLS CA cert: its ssh_ca client
        # verifies OpenBao's TLS when signing certs, and the emitted `ssh.ca`
        # block reads the `clan-destiny-vault-common` generator
        # (vaultCommonVars.files.tlsCaCert) for it. That generator is declared
        # only when the vault client is enabled, so enable it here to make the
        # backups module self-sufficient. This is a normal-priority assignment
        # (not mkDefault) so it overrides certbot-vault-agent.nix's
        # `mkDefault false`; it still merges harmlessly with a host that
        # explicitly enables the vault client (e.g. ashpool) and only errors if
        # a host explicitly DISABLES it while participating in SSH transport,
        # which is a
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
      # presented certificate to `sshd-agent` via the SSH_USER_AUTH file (AR-1§5.7).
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
