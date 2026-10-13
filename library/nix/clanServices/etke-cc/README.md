<!--
SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>

SPDX-License-Identifier: GPL-3.0-only
-->

# clan-destiny/etke-cc

The etke.cc QEMU VM and its backup.

The single `host` role machine runs the VM (`clan-destiny.etke-cc`) and
pushes the directory holding its raw disk image to the single
`backups-receiver` machine over the `clan-destiny.backups` rsync transport.
The pre/post hooks take a consistent snapshot of the live VM over its QMP
socket (see destiny-core's qemu-backup-hooks).

The VM's per-machine options without defaults (vlanId, macAddress,
rootAuthorizedKeys) still come from the host machine's own configuration.

## Where each piece of the backup job comes from

This service does not build the job row. `flake.lib.backups.jobsByName` builds
it once, at the flake level, from this instance's resolved roles, and
`clan-destiny.backups.jobsByName` holds it on *every* machine of the clan —
not only on the two ends of the job.

A row may therefore only hold values that read the same on every host. The
four QMP hooks cannot: they are store paths, wrapping destiny-core's
qemu-backup-hooks with the serving machine's own `clan-destiny.etke-cc`
options. The `host` role adds them to its own row, in its own machine's
evaluation, so no other host's `/etc/clan-destiny-backups.json` depends on
them. The receiver adds nothing; `sshd-agent` never reads a hook field.

The disk image is `roles.host.settings.diskImage`, not a machine option,
because the flake level has no NixOS `config` to read; the row's `localPath`
is `dirOf` it. The role module assigns the setting to
`clan-destiny.etke-cc.diskImage`, so there is one source of truth. To move the
image, set `roles.host.machines.<name>.settings.diskImage` in the inventory
and not the machine's own configuration.
