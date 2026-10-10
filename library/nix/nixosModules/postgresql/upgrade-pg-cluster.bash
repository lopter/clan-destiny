#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: upgrade-pg-cluster --old-datadir DIR --new-datadir DIR
                          --old-bindir DIR --new-bindir DIR
                          [--jobs N] [--check]

  --check   run pg_upgrade --check (validate only; still initdb's the new dir)
  --jobs N  parallel workers (default: nproc)
EOF
}

parsed=$(getopt \
  --name upgrade-pg-cluster \
  --options hj: \
  --longoptions help,old-datadir:,new-datadir:,old-bindir:,new-bindir:,jobs:,check \
  -- "$@") || { usage; exit 2; }
eval set -- "$parsed"

old_datadir="" new_datadir="" old_bindir="" new_bindir="" check=0
jobs="$(nproc)"
while true; do
  case "$1" in
    --old-datadir) old_datadir="$2"; shift 2 ;;
    --new-datadir) new_datadir="$2"; shift 2 ;;
    --old-bindir) old_bindir="$2"; shift 2 ;;
    --new-bindir) new_bindir="$2"; shift 2 ;;
    -j | --jobs) jobs="$2"; shift 2 ;;
    --check) check=1; shift ;;
    -h | --help) usage; exit 0 ;;
    --) shift; break ;;
    *) usage; exit 2 ;;
  esac
done

for var in old_datadir new_datadir old_bindir new_bindir; do
  if [ -z "${!var}" ]; then
    echo "missing required --${var//_/-}" >&2
    usage
    exit 2
  fi
done

if [ ! -e "$old_datadir/PG_VERSION" ]; then
  echo "no cluster at $old_datadir — nothing to upgrade" >&2
  exit 1
fi

if systemctl is-active --quiet postgresql.service; then
  echo "stopping postgresql.service..." >&2
  systemctl stop postgresql.service
fi

install -d -o postgres -g postgres -m 0700 "$new_datadir"

# --clone invariant preflight. `pg_upgrade --clone` reflinks (btrfs) /
# block-clones (ZFS) the old cluster's files into the new one, which requires
# BOTH clusters on ONE filesystem that actually supports cloning. Our layout
# always satisfies this (old and new are sibling subdirs of the single tuned
# volume), so these checks are a guard against a broken mount or a misconfigured
# dataDir — and, crucially, they fail clearly HERE instead of as an opaque
# mid-pg_upgrade error. (1) same filesystem:
old_fs=$(stat -c %m "$old_datadir")
new_fs=$(stat -c %m "$new_datadir")
if [ "$old_fs" != "$new_fs" ]; then
  echo "refusing --clone: old and new clusters are on different filesystems:" >&2
  echo "  old $old_datadir -> mount $old_fs" >&2
  echo "  new $new_datadir -> mount $new_fs" >&2
  echo "both must live on the one tuned /stash/volumes/postgres volume." >&2
  exit 1
fi
# (2) that filesystem supports reflink/block-clone — probe it directly (a tiny
# reflinked copy next to the new datadir; both files removed immediately, and
# NOT inside new_datadir, which initdb requires empty).
probe_src=$(mktemp -p "$(dirname "$new_datadir")" .pg-clone-probe.XXXXXX)
probe_dst="$probe_src.reflink"
if ! cp --reflink=always "$probe_src" "$probe_dst" 2>/dev/null; then
  rm -f "$probe_src" "$probe_dst"
  echo "refusing --clone: $new_fs does not support reflink/block-clone;" >&2
  echo "pg_upgrade --clone would fail. (ZFS: enable the pool 'block_cloning'" >&2
  echo "feature; btrfs is native; ext4/tmpfs are not supported.)" >&2
  exit 1
fi
rm -f "$probe_src" "$probe_dst"

# Match the OLD cluster's data-checksum state so pg_upgrade does not abort on a
# checksum-version mismatch (PG18 initdb defaults checksums ON; a pre-18 cluster
# is almost certainly OFF).
if "$old_bindir/pg_controldata" "$old_datadir" | grep -qE 'Data page checksum version: *0'; then
  ck=--no-data-checksums
else
  ck=--data-checksums
fi
echo "initdb new cluster ($ck)..." >&2
runuser -u postgres -- "$new_bindir/initdb" -D "$new_datadir" "$ck" --encoding=UTF8 --locale=C

# pg_upgrade writes working files (logs, delete_old_cluster.sh) into its cwd:
# a private, postgres-writable directory rather than shared /tmp itself. Kept in
# place so the logs survive a failure for inspection.
workdir="$(mktemp -d --tmpdir pg-upgrade.XXXXXX)"
chown postgres:postgres "$workdir"
cd "$workdir" || exit 1

pg_upgrade_args=(
  --old-datadir "$old_datadir" --new-datadir "$new_datadir"
  --old-bindir "$old_bindir" --new-bindir "$new_bindir"
  --clone --jobs "$jobs"
)
[ "$check" = 1 ] && pg_upgrade_args+=(--check)

echo "pg_upgrade --clone (workdir: $workdir)..." >&2
runuser -u postgres -- "$new_bindir/pg_upgrade" "${pg_upgrade_args[@]}"

if [ "$check" = 0 ]; then
  cat >&2 <<EOF

pg_upgrade complete. Next:
  1. set clan-destiny.postgresql.package = the new major
  2. nixos-rebuild switch
PG18 pg_upgrade carries planner statistics across the upgrade, so a post-upgrade
'vacuumdb --all --analyze-only' is an optional refresh, not a required step. The
old cluster at $old_datadir is left intact for rollback.
EOF
fi
