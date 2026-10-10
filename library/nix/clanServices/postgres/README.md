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
module, the dumps, the backup job on both ends, and the receiver's dataset
all follow role membership.
