#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash zfs gptfdisk util-linux coreutils gawk gnugrep

# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# shellcheck shell=bash
#
# create-games-zpool.sh — ONE-OFF, run as root ON wks-sfo-wintermute.
#
# Converts the old Windows "D:" data partition (nvme0n1p5, ~1.7 TB NTFS) into the
# encrypted `wintermute-games` ZFS pool, preserving the Windows OS partitions
# (p1-p4) so Windows keeps booting.
#
# Spec: ~/archives/claude/clan-destiny/archives/2026-05-30_wintermute_gaming_setup_v2.md  (§4.3)
#
# THIS IS DESTRUCTIVE: it wipes nvme0n1p5. Everything currently there is
# re-downloadable (Steam/GOG/Battle.net); back up any game saves/mods that live
# ONLY on this partition (not on the Windows C: drive) first — see spec §4.1.
#
#   !! NEVER point this (or disko) at the whole disk — that would wipe Windows. !!
#
# The pool/datasets are created with mountpoint=legacy and are NOT mounted here;
# after this succeeds, wire them into NixOS per spec §4.4 (boot.zfs.extraPools +
# fileSystems) and rebuild.
#
# Usage:  sudo ./create-games-zpool.sh
# All tools (zfs, gptfdisk, util-linux, …) are pulled from nixpkgs by the
# nix-shell shebang above — nothing needs to be installed on the host. Requires
# `<nixpkgs>` to be resolvable (NixOS default) plus store/network access to
# realise anything not already cached. If sudo can't find nix-shell on its PATH,
# run it from a root shell instead (`sudo -i`, then the script path).

set -euo pipefail

# --- Constants -------------------------------------------------------------

# The Mushkin 2 TB drive that dual-boots Windows. by-id paths are stable and
# encode the serial, so resolving them is itself a safety check.
readonly DISK="/dev/disk/by-id/nvme-MKNSSDPE2TB-D8_MK201204100725E6C_1"
readonly PARTNUM=5
readonly PART="${DISK}-part${PARTNUM}"

readonly POOL="wintermute-games"
readonly KEY_DIR="/run/zfs-keys"                              # load-zfs-keys default; persists post-boot
readonly KEY="${KEY_DIR}/zpool-${POOL}.key"
readonly SYSTEM_KEY="${KEY_DIR}/zpool-wintermute-system.key"  # sanity: is this the right keystore?

readonly EXPECT_HOST="wks-sfo-wintermute"

# --- Helpers ---------------------------------------------------------------

die() { printf '\nerror: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

confirm() {
  local want="$1" got
  printf '\n%s\n' "$2"
  printf 'Type exactly  %s  to proceed (anything else aborts): ' "$want"
  read -r got || true
  [[ "$got" == "$want" ]] || die "aborted (got: '${got}')"
}

# Remount the keystore read-only again on exit if we made it read-write.
KEYSTORE_RW=0
cleanup() {
  if (( KEYSTORE_RW )); then
    mount -o remount,ro "$KEY_DIR" 2>/dev/null \
      || printf 'warning: failed to remount %s read-only; do it by hand\n' "$KEY_DIR" >&2
  fi
}
trap cleanup EXIT

# --- Pre-flight checks -----------------------------------------------------

(( EUID == 0 )) || die "must run as root (try: sudo $0)"

host="$(uname -n)"
[[ "$host" == "$EXPECT_HOST" ]] \
  || die "hostname is '$host', expected '$EXPECT_HOST' — refusing to touch disks on the wrong machine"

[[ -b "$DISK" ]] || die "whole disk not found: $DISK (right machine?)"
[[ -b "$PART" ]] || die "target partition not found: $PART"

# Verify PART really is partition #5 of DISK (defends against by-id surprises).
part_kname="$(basename "$(realpath "$PART")")"                 # e.g. nvme0n1p5
disk_kname="$(basename "$(realpath "$DISK")")"                 # e.g. nvme0n1
sys_partn="$(cat "/sys/class/block/${part_kname}/partition" 2>/dev/null || true)"
sys_parent="$(basename "$(realpath "/sys/class/block/${part_kname}/..")")"
[[ "$sys_partn" == "$PARTNUM" ]]    || die "$PART is partition '$sys_partn', expected $PARTNUM"
[[ "$sys_parent" == "$disk_kname" ]] || die "$PART's parent disk is '$sys_parent', expected '$disk_kname'"

# Must not be mounted.
if awk -v d="/dev/${part_kname}" '$1==d{f=1} END{exit !f}' /proc/mounts; then
  die "/dev/${part_kname} is mounted — unmount it first"
fi

# Pool must not already exist / be imported.
if zpool list -H -o name 2>/dev/null | grep -qx "$POOL"; then
  die "zpool '$POOL' already exists/imported — nothing to do"
fi

# Keystore sanity.
mountpoint -q "$KEY_DIR" \
  || die "$KEY_DIR is not a mountpoint — the USB keystore isn't mounted (did the box boot normally?)"
[[ -e "$SYSTEM_KEY" ]] \
  || die "$SYSTEM_KEY not found under $KEY_DIR — is this really the wintermute keystore?"
# Reuse a pre-provisioned key if it's already on the keystore; otherwise generate
# one in step 3. (keyformat=passphrase reads the file's content as the passphrase.)
if [[ -e "$KEY" ]]; then
  KEY_EXISTS=1
  keysize="$(stat -c%s "$KEY" 2>/dev/null || echo 0)"
  (( keysize >= 8 )) \
    || die "$KEY exists but is only ${keysize} bytes — passphrase keys must be >= 8 bytes; check the file"
else
  KEY_EXISTS=0
fi

# Current state of the partition.
fstype="$(blkid -o value -s TYPE "$PART" 2>/dev/null || true)"
[[ "$fstype" == "zfs_member" ]] \
  && die "$PART already holds a ZFS label (zfs_member) — refusing to wipe a pool"

# --- Show the user exactly what will happen --------------------------------

log "Target disk layout (Windows lives on p1-p4; ONLY p${PARTNUM} is touched):"
lsblk -o NAME,SIZE,FSTYPE,PARTTYPENAME,MOUNTPOINTS "$DISK" || true
printf '\nPartition table:\n'
sgdisk -p "$DISK" || true
printf '\nTarget partition %s -> /dev/%s; current FS type: %s\n' "$PART" "$part_kname" "${fstype:-<none>}"

if (( KEY_EXISTS )); then
  key_step="3. use the EXISTING pool passphrase already at ${KEY}"
else
  key_step="3. write a fresh random pool passphrase to ${KEY}"
fi

confirm "wipe ${part_kname}" \
"This will IRREVERSIBLY:
  1. set the GPT type of ${disk_kname} partition ${PARTNUM} to ZFS (BF01) so Windows ignores it
  2. wipe all filesystem signatures on /dev/${part_kname} (currently: ${fstype:-<none>})
  ${key_step}
  4. create the encrypted zpool '${POOL}' on /dev/${part_kname}
  5. create datasets ${POOL}/content and ${POOL}/prefixes

The Windows OS partitions (p1-p4) are NOT touched.
Make sure any saves/mods that live ONLY on this partition are backed up (spec §4.1)."

# --- 1. Make Windows ignore the partition ----------------------------------

log "Setting GPT partition type ${PARTNUM} -> BF01 (ZFS) on ${DISK}"
sgdisk -t "${PARTNUM}:BF01" "$DISK"

# --- 2. Clear the old NTFS signature ---------------------------------------

log "Wiping filesystem signatures on ${PART}"
wipefs -a "$PART"

# --- 3. Pool passphrase on the USB keystore --------------------------------
# Reuse the pre-provisioned key if present. Otherwise the keystore is mounted
# read-only at $KEY_DIR (persisted from initrd); remount read-write briefly,
# write a one-time random passphrase, remount read-only.

if (( KEY_EXISTS )); then
  log "Reusing existing pool passphrase at ${KEY} (${keysize} bytes)"
else
  log "Writing a fresh random pool passphrase to ${KEY}"
  mount -o remount,rw "$KEY_DIR"
  KEYSTORE_RW=1
  head -c 32 /dev/urandom | base64 -w0 | tee "$KEY" >/dev/null
  sync
  mount -o remount,ro "$KEY_DIR"
  KEYSTORE_RW=0
fi

# --- 4. Create the ENCRYPTED pool ------------------------------------------
# Single vdev, no redundancy (content is re-downloadable). Options mirror
# ZfsBaseRootFsOptions from disko.nix (incl. encryption).

log "Creating encrypted zpool '${POOL}' on ${PART}"
zpool create -f \
  -o ashift=12 -o autotrim=on \
  -O acltype=posix -O aclmode=passthrough \
  -O atime=off -O relatime=on \
  -O compression=zstd -O xattr=sa -O dnodesize=auto \
  -O encryption=on -O keyformat=passphrase \
  -O "keylocation=file://${KEY}" \
  -O mountpoint=legacy \
  -O com.sun:auto-snapshot=false \
  "$POOL" "$PART"

# --- 5. Datasets (inherit encryption from the pool root) -------------------

log "Creating datasets"
zfs create -o recordsize=1M "${POOL}/content"            # game files (large sequential)
zfs create -o "com.sun:auto-snapshot=true" "${POOL}/prefixes"   # Wine/Proton prefixes + saves

# --- Done ------------------------------------------------------------------

log "Done. Pool status:"
zpool status "$POOL"
printf '\n'
zfs list -r -o name,used,avail,mountpoint,encryption "$POOL"

cat <<EOF

Next steps:
  * Make sure the key is backed up, alongside the system key:
        ${KEY}
    Lose it and the pool is unrecoverable (its content is re-downloadable, but you'd
    have to recreate the pool).
  * Wire the pool into NixOS (spec §4.4) in machines/${EXPECT_HOST}/disko.nix:
        boot.zfs.extraPools = [ "${POOL}" ];
        fileSystems."/stash/games"          = { device = "${POOL}/content";  fsType = "zfs"; options = [ "nofail" ]; };
        fileSystems."/stash/games/prefixes" = { device = "${POOL}/prefixes"; fsType = "zfs"; options = [ "nofail" ]; };
    then rebuild and confirm /stash/games + /stash/games/prefixes mount and Windows still boots.
EOF
