<!--
SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>

SPDX-License-Identifier: GPL-3.0-only
-->

# clan-destiny/postgres

PostgreSQL servers with central dump-based backups.

Machines holding the `server` role (assigned via the `postgres` inventory
tag) run a PostgreSQL cluster with `clan-destiny.postgresql.backup` dumps
enabled, and push their dump directory to the instance's single
`backups-receiver` machine over the `clan-destiny.backups` rsync transport.
The receiver stores each server's dumps under
`<baseDir>/<zone>/postgres`, one dedicated ZFS dataset per zone.

Adding or moving a PostgreSQL instance is one inventory edit: the cluster
module, the dumps, the backup job, and the receiver's dataset all follow role
membership.

## Where each piece of the backup job comes from

This service does not build the job rows. `flake.lib.backups.jobsByName`
builds them once, at the flake level, from this instance's resolved roles, and
`clan-destiny.backups.jobsByName` holds them on *every* machine of the clan —
not only on the two ends of a job.

A row may therefore only hold values that read the same on every host. The two
hook programs cannot: they are store paths, built from the serving machine's
own `clan-destiny.postgresql` options. The `server` role adds them to its own
row, in its own machine's evaluation, so no other host's
`/etc/clan-destiny-backups.json` depends on the PostgreSQL package. The
receiver adds nothing; `sshd-agent` never reads a hook field.

The dump directory is `roles.server.settings.dumpDir`, not a machine option,
because the flake level has no NixOS `config` to read. The role module assigns
it to `clan-destiny.postgresql.backups.dumpDir`, so there is one source of
truth. To give one server a different directory, set
`roles.server.machines.<name>.settings.dumpDir` in the inventory — never the
machine's own configuration, because clan-core merges machine settings on top
of role settings in one `evalModules` call, so the inventory is the place for
the exception and both ends then see it.
