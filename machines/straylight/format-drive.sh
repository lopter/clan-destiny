#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash zfs gptfdisk util-linux cryptsetup coreutils gawk gnugrep

# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# shellcheck shell=bash
#
# format-drive.sh — ONE-OFF, run as root ON the straylight installer
# (the "clan-destiny-rescue-asahi" rescue environment booted on the MacBook Air).
#
# Asahi/macOS coexistence: this Mac dual-boots macOS + the Asahi UEFI chain, so we
# CANNOT use disko against the whole disk. We only ADD two partitions in the free
# space between the EFI system partition (p4) and the RecoveryOSContainer (p5), and
# never touch the existing GPT entries p1..p5.
#
#   > DANGER: Damage to the GPT partition table, first partition
#   > (iBootSystemContainer), or the last partition (RecoveryOSContainer) could
#   > render the Mac unbootable and unrecoverable without another computer.
#   See: machines/straylight/disko.nix and
#        https://github.com/nix-community/nixos-apple-silicon/blob/main/docs/uefi-standalone.md
#
# What this does (all NON-destructive to p1..p5):
#   1. set networking.hostId in the installer (zgenhostid) BEFORE any ZFS call, so
#      the pool is stamped with straylight's hostId and imports cleanly post-reboot;
#   2. create p6 = 32 GiB swap (encrypted at boot with an ephemeral key by NixOS'
#      swapDevices.randomEncryption — nothing to format here);
#   3. create p7 = LUKS2 container (opened at boot with the detached USB keyfile),
#      formatted/opened here with that same keyfile;
#   4. create the `straylight-system` zpool INSIDE the LUKS mapping (no ZFS-native
#      encryption: it isn't hw-accelerated on aarch64 — see disko.nix), plus the
#      datasets, then mount the whole tree at ${TARGET:-/mnt}.
#
# After this succeeds, run the install from your workstation:
#   clan machines install straylight --phases install \
#       --host-key-check none --target-host root@straylight
#
# IMPORTANT — the mountpoint is /mnt, NOT /tmp:
#   `clan install` drives nixos-anywhere; its `install` phase runs
#   `nixos-install` with no --root (so it installs into /mnt) and untars extra
#   files into /mnt. Mounting the target at /tmp would make the install write into
#   an empty /mnt and produce a broken system. Override with TARGET=... only if you
#   know nixos-anywhere is looking elsewhere.
#
# Usage:  sudo TARGET=/mnt ./format-drive.sh
# All tools are pulled from nixpkgs by the nix-shell shebang; if sudo can't find
# nix-shell on its PATH, run from a root shell (`sudo -i`, then the script path).

set -euo pipefail

# --- Constants -------------------------------------------------------------

# Whole disk by-id (encodes the serial, so resolving it is itself a safety check).
# Matches `nvmeSSD` in machines/straylight/disko.nix.
readonly DISK_ID="nvme-APPLE_SSD_AP1024Z_0ba01e018304aa3c"
readonly DISK="/dev/disk/by-id/${DISK_ID}"

# New partition slots. p1..p5 already exist (p4=ESP, p5=RecoveryOSContainer), so
# the next free GPT slots are 6 and 7. These MUST match diskPart in disko.nix:
#   swap        -> swapDevices[].device = diskPart 6 nvmeSSD
#   LUKS system -> boot.initrd.luks.devices.straylight-system.device = diskPart 7 nvmeSSD
readonly SWAP_PARTNUM=6
readonly LUKS_PARTNUM=7
readonly SWAP_PART="${DISK}-part${SWAP_PARTNUM}"
readonly LUKS_PART="${DISK}-part${LUKS_PARTNUM}"

# Existing, PRESERVED partitions we mount / sanity-check but never rewrite.
readonly ESP_PART="${DISK}-part4"        # vfat "EFI - NIXOS", becomes /boot
readonly RECOVERY_PART="${DISK}-part5"   # APFS RecoveryOSContainer (last partition)

readonly SWAP_SIZE="32G"                 # ephemeral-key swap, per disko.nix

# LUKS mapping + zpool names, per machines/straylight/disko.nix.
readonly LUKS_NAME="straylight-system"
readonly POOL="straylight-system"

# Detached keyfile: 4096 bytes at offset 68 KiB inside the USB stick. Same device,
# offset and size are used by boot.initrd.luks.devices.straylight-system in
# disko.nix (keyFile / keyFileOffset / keyFileSize) — they MUST match or the box
# won't unlock at boot.
readonly KEY_DEV="/dev/disk/by-id/usb-SanDisk_Cruzer_Fit_4C530001090616105200-0:0"
readonly KEY_OFFSET=$((68 * 1024))       # 69632
readonly KEY_SIZE=4096

# networking.hostId for straylight (destiny-config: machines/straylight/configuration.nix).
# Stamped into the installer BEFORE any ZFS call so the pool records the right host.
readonly HOSTID="e6659b30"

# Where we build the target filesystem tree (see IMPORTANT note in the header).
readonly TARGET="${TARGET:-/mnt}"

readonly EXPECT_HOST="clan-destiny-rescue-asahi"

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

# Mount a legacy-mountpoint ZFS dataset, creating its mountpoint first.
mount_zfs() { # <dataset-relpath> <target-subdir>
  local ds="${POOL}/$1" dir="${TARGET}/$2"
  mkdir -p "$dir"
  mount -t zfs "$ds" "$dir"
}

# --- Pre-flight checks -----------------------------------------------------

(( EUID == 0 )) || die "must run as root (try: sudo $0)"

host="$(uname -n)"
[[ "$host" == "$EXPECT_HOST" ]] \
  || die "hostname is '$host', expected '$EXPECT_HOST' — refusing to touch disks on the wrong machine"

[[ -b "$DISK" ]]          || die "system disk not found: $DISK (right machine? USB/NVMe visible?)"
[[ -b "$ESP_PART" ]]      || die "ESP partition not found: $ESP_PART"
[[ -b "$RECOVERY_PART" ]] || die "recovery partition not found: $RECOVERY_PART"

# Confirm the disk still has EXACTLY the layout we expect, so we know p6/p7 are
# free slots and we are not about to renumber/overwrite anything.
esp_type="$(blkid -o value -s TYPE "$ESP_PART" 2>/dev/null || true)"
rec_type="$(blkid -o value -s TYPE "$RECOVERY_PART" 2>/dev/null || true)"
[[ "$esp_type" == "vfat" ]] \
  || die "$ESP_PART is '${esp_type:-<none>}', expected vfat (the 'EFI - NIXOS' ESP) — layout changed, aborting"
[[ "$rec_type" == "apfs" ]] \
  || die "$RECOVERY_PART is '${rec_type:-<none>}', expected apfs (RecoveryOSContainer) — layout changed, aborting"

# p6/p7 must NOT already exist (prior run, or slots taken) — refuse rather than clobber.
for p in "$SWAP_PART" "$LUKS_PART"; do
  [[ -e "$p" ]] && die "$p already exists — a previous run left partitions behind. Clean up (sgdisk -d ${SWAP_PARTNUM}/${LUKS_PARTNUM}) before re-running, or the pool/LUKS may hold data."
done

# Enough contiguous free space for swap + at least a token LUKS partition?
free_sectors="$(sgdisk -p "$DISK" 2>/dev/null | awk '/Total free space is/ {print $5}')"
[[ -n "$free_sectors" ]] || die "could not read free space from sgdisk -p $DISK"
# Sector size is 4096 on this drive; 32 GiB swap = 8388608 sectors.
(( free_sectors > 8388608 + 4096 )) \
  || die "only ${free_sectors} free sectors — not enough for a ${SWAP_SIZE} swap + LUKS pool"

# USB keyfile device present and key region provisioned (non-zero).
[[ -b "$KEY_DEV" ]] \
  || die "LUKS keyfile device not found: $KEY_DEV — plug in the SanDisk key stick and retry"
key_hash="$(dd if="$KEY_DEV" bs="$KEY_SIZE" count=1 skip="$KEY_OFFSET" iflag=skip_bytes status=none | sha256sum | cut -d' ' -f1)"
zero_hash="$(head -c "$KEY_SIZE" /dev/zero | sha256sum | cut -d' ' -f1)"
[[ "$key_hash" != "$zero_hash" ]] \
  || die "key region ($KEY_SIZE bytes @ offset $KEY_OFFSET on $KEY_DEV) is all zeros — the keyfile isn't provisioned. Write it first, or you'll create an unrecoverable pool."

# Pool must not already exist / be imported.
if zpool list -H -o name 2>/dev/null | grep -qx "$POOL"; then
  die "zpool '$POOL' already exists/imported — export/destroy it first (nothing done)"
fi

# LUKS mapping name must be free.
[[ -e "/dev/mapper/${LUKS_NAME}" ]] \
  && die "/dev/mapper/${LUKS_NAME} already exists — close it first (cryptsetup close ${LUKS_NAME})"

# TARGET must be empty / not already a mountpoint tree.
if mountpoint -q "$TARGET"; then
  die "$TARGET is already a mountpoint — unmount it first (umount -R $TARGET)"
fi

# --- Show the user exactly what will happen --------------------------------

log "Current partition table (p1..p5 are PRESERVED; only p${SWAP_PARTNUM}/p${LUKS_PARTNUM} are added):"
sgdisk -p "$DISK" || true
printf '\nUSB keyfile: %s @ offset %d, %d bytes; sha256=%s\n' \
  "$KEY_DEV" "$KEY_OFFSET" "$KEY_SIZE" "$key_hash"
printf 'Back this key up: lose these %d bytes and the pool is unrecoverable.\n' "$KEY_SIZE"

confirm "format straylight" \
"This will, on ${DISK}:
  1. run 'zgenhostid -f ${HOSTID}' in the installer (moves the /etc/hostid symlink aside)
  2. create p${SWAP_PARTNUM} = ${SWAP_SIZE} swap (type 8200)         — no encryption here; NixOS randomEncryption does it at boot
  3. create p${LUKS_PARTNUM} = LUKS2 container (type 8309) over the remaining free space
  4. luksFormat + open p${LUKS_PARTNUM} as /dev/mapper/${LUKS_NAME} using the USB keyfile
  5. create the '${POOL}' zpool (NO zfs-native encryption) + datasets
  6. mount the whole tree at ${TARGET}

Existing partitions p1..p5 (macOS, Asahi boot, ESP, RecoveryOSContainer) are NOT touched.
Nothing is written to disk until you confirm."

# --- 1. Stamp the hostId BEFORE any ZFS call -------------------------------
# Mirrors mkZpool's preCreateHook (library/nix/flake-module.nix): the installer
# ships /etc/hostid as a symlink into the read-only store; move it aside so
# zgenhostid can write a real file, then stamp straylight's hostId so the pool is
# owned by the right host and imports without a force at first boot.

log "Setting hostId to ${HOSTID}"
if [[ -L /etc/hostid ]]; then
  mv /etc/hostid /etc/hostid.orig
fi
zgenhostid -f "$HOSTID"
got_hostid="$(hostid || true)"
[[ "$got_hostid" == "$HOSTID" ]] \
  || printf 'warning: hostid reads back as %s, expected %s — check /etc/hostid before installing\n' "$got_hostid" "$HOSTID" >&2

# --- 2/3. Create the two new partitions ------------------------------------
# start '0' picks the first aligned sector of the (single) free block between p4
# and p5; the LUKS partition's end '0' fills that block up to just before p5.

log "Creating p${SWAP_PARTNUM} (swap, ${SWAP_SIZE}) and p${LUKS_PARTNUM} (LUKS) in the free space"
sgdisk \
  -n "${SWAP_PARTNUM}:0:+${SWAP_SIZE}" -t "${SWAP_PARTNUM}:8200" -c "${SWAP_PARTNUM}:straylight-swap" \
  -n "${LUKS_PARTNUM}:0:0"            -t "${LUKS_PARTNUM}:8309" -c "${LUKS_PARTNUM}:straylight-luks-system" \
  "$DISK"

partprobe "$DISK" || true
udevadm settle
[[ -b "$SWAP_PART" ]] || die "kernel did not pick up $SWAP_PART after partprobe"
[[ -b "$LUKS_PART" ]] || die "kernel did not pick up $LUKS_PART after partprobe"

# Swap (p6) is intentionally left raw: NixOS swapDevices.randomEncryption sets up a
# fresh dm-crypt with a throwaway key and mkswaps it on every boot, so anything we
# wrote here would just be overwritten.

# --- 4. LUKS container over p7 ---------------------------------------------

log "luksFormat ${LUKS_PART} (LUKS2, USB keyfile)"
# --sector-size 4096: keep the crypto sector aligned with the drive's native 4Kn
# block AND the pool's ashift=12, so one ZFS 4K block == one crypto sector == one
# device block (no read-modify-write). cryptsetup would pick 4096 here anyway
# (the crypto sector can't be smaller than the 4096-byte logical block), but
# pinning it is self-documenting and safe if this is ever reused on a 512e disk.
# It is recorded in the LUKS2 header, so `open`/initrd need no matching flag.
cryptsetup luksFormat --type luks2 --batch-mode \
  --sector-size 4096 \
  --key-file "$KEY_DEV" --keyfile-offset "$KEY_OFFSET" --keyfile-size "$KEY_SIZE" \
  "$LUKS_PART"

log "Opening ${LUKS_PART} as /dev/mapper/${LUKS_NAME}"
# allowDiscards + bypassWorkqueues mirror luksSettings in disko.nix.
cryptsetup open --type luks2 \
  --key-file "$KEY_DEV" --keyfile-offset "$KEY_OFFSET" --keyfile-size "$KEY_SIZE" \
  --allow-discards --perf-no_read_workqueue --perf-no_write_workqueue \
  "$LUKS_PART" "$LUKS_NAME"

# --- 5. Pool + datasets (no zfs-native encryption; it lives inside LUKS) ----
# rootFsOptions mirror ZfsBaseRootFsOptions in machines/nsrv-sfo-ashpool/disko.nix
# MINUS encryption/keyformat/keylocation. mountpoint=legacy: we mount via the
# fileSystems option in NixOS, so mount by hand here too. -R sets a temporary
# altroot and cachefile=none (nothing baked into the installed system).

log "Creating zpool '${POOL}' on /dev/mapper/${LUKS_NAME}"
zpool create -f \
  -o ashift=12 -o autotrim=on \
  -O acltype=posix -O aclmode=passthrough \
  -O atime=on -O relatime=on \
  -O compression=zstd -O xattr=sa -O dnodesize=auto \
  -O "com.sun:auto-snapshot=false" \
  -O mountpoint=legacy \
  -R "$TARGET" \
  "$POOL" "/dev/mapper/${LUKS_NAME}"

log "Creating datasets"
zfs create "${POOL}/root"
zfs create -o devices=off -o setuid=off "${POOL}/nix"
zfs create -o devices=off -o setuid=off "${POOL}/var"
zfs create -o devices=off -o setuid=off "${POOL}/tmp"
zfs create -o "com.sun:auto-snapshot=true" -o devices=off -o setuid=off "${POOL}/stash"
# `home` is a canmount=off container that is never mounted itself; it just gives
# the /stash/home/<user> datasets a common parent to inherit devices=off/setuid=off
# from. It holds no data directly, so it opts out of snapshots — the per-user
# datasets below set their own com.sun:auto-snapshot=true.
zfs create -o canmount=off -o "com.sun:auto-snapshot=false" -o devices=off -o setuid=off "${POOL}/home"
zfs create -o "com.sun:auto-snapshot=true" "${POOL}/home/kal"
zfs create -o "com.sun:auto-snapshot=true" -o snapdir=hidden "${POOL}/home/kal/syncthing"

# --- 6. Mount the whole tree at ${TARGET} ----------------------------------

log "Mounting the tree at ${TARGET}"
mkdir -p "$TARGET"
mount -t zfs "${POOL}/root" "$TARGET"
mount_zfs nix   nix
mount_zfs var   var
mount_zfs tmp   tmp
mount_zfs stash stash
mount_zfs home/kal            stash/home/kal
mount_zfs home/kal/syncthing  stash/home/kal/syncthing

# Reuse the existing ESP (already vfat, labelled "EFI - NIXOS"); do NOT reformat.
log "Mounting ESP ${ESP_PART} at ${TARGET}/boot"
mkdir -p "${TARGET}/boot"
mount -o umask=077 "$ESP_PART" "${TARGET}/boot"

# --- Done ------------------------------------------------------------------

log "Done. Layout:"
sgdisk -p "$DISK" || true
printf '\n'
zfs list -r -o name,used,avail,mountpoint "$POOL"
printf '\nMounted tree:\n'
findmnt -R "$TARGET" || true

cat <<EOF

Next steps:
  * From your workstation, run the install (writes into ${TARGET}):
        clan machines install straylight --phases install \\
            --host-key-check none --target-host root@straylight

  * disko.nix partition numbers must match what this script created:
        swap -> diskPart ${SWAP_PARTNUM}   (currently 'diskPart 5' in machines/straylight/disko.nix)
        luks -> diskPart ${LUKS_PARTNUM}   (currently 'diskPart 6')
    p4 (/boot / diskPart 4) is already correct.

  * When you are ready to reboot into the installed system, export the pool first
    so it imports cleanly (forceImportRoot = false):
        umount -Rv ${TARGET}
        swapoff -a || true
        zpool export ${POOL}
        cryptsetup close ${LUKS_NAME}
    (the nixos-anywhere 'reboot' phase does the umount + export for you.)

  * Back up the ${KEY_SIZE}-byte keyfile @ offset ${KEY_OFFSET} on ${KEY_DEV}
    (sha256 ${key_hash}) — it is the ONLY way to unlock the pool.
EOF
