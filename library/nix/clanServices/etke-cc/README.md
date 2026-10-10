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
