#!/usr/bin/env nix-shell
#!nix-shell -i bash --pure --keep GPG_TTY
#!nix-shell -I nixpkgs=https://github.com/NixOS/nixpkgs/archive/c56a87d8e41ce69bd2af57eb35dcc117a9dfca33.tar.gz
#!nix-shell -p bash coreutils git gnupg jq mkpasswd perl sops
# shellcheck shell=bash

# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# Rehash the passwords of the `clan-destiny-user-passwords` vars with
# yescrypt, and remove the trailing newline of each password and hash.
#
# Run it from a clan-destiny checkout, with the key that decrypts the vars. It
# commits the changes of the vars directory. A user that is already migrated
# is not changed, thus a second run does nothing.
#
# nixpkgs is nixos-26.05 at the time of writing.

set -euo pipefail
shopt -s inherit_errexit nullglob

readonly generator_dir="vars/shared/clan-destiny-user-passwords"
readonly yescrypt_prefix="\$y\$"

migrated_users=()

main() {
    cd "$(git rev-parse --show-toplevel)"
    if [ ! -d "$generator_dir" ]; then
        die "no directory $generator_dir in $(pwd), run this script from a clan-destiny checkout"
    fi

    local hash_dirs=("$generator_dir"/*-password-hash)
    if [ "${#hash_dirs[@]}" -eq 0 ]; then
        die "no *-password-hash var in $generator_dir"
    fi

    local hash_dir
    for hash_dir in "${hash_dirs[@]}"; do
        local user_name
        user_name="$(basename "$hash_dir")"
        migrate_user "${user_name%-password-hash}"
    done

    commit
}

die() {
    printf >&2 "%s: error: %s\n" "$(basename "$0")" "$1"
    exit 1
}

log() {
    printf >&2 "%s: %s\n" "$(basename "$0")" "$1"
}

migrate_user() {
    local user_name="$1"
    local password_file="$generator_dir/$user_name-password/secret"
    local hash_file="$generator_dir/$user_name-password-hash/secret"

    if [ ! -f "$password_file" ]; then
        die "$user_name: no password var at $password_file, the hash cannot be recomputed without it"
    fi
    if [ ! -f "$hash_file" ]; then
        die "$user_name: no hash var at $hash_file"
    fi

    local stored_password stored_hash
    decrypt stored_password "$password_file"
    decrypt stored_hash "$hash_file"

    local password="${stored_password%$'\n'}"
    local hash="${stored_hash%$'\n'}"
    if [ -z "$password" ]; then
        die "$user_name: the password var at $password_file is empty"
    fi
    if ! verify "$password" "$hash"; then
        die "$user_name: the password var does not match the hash var (scheme ${hash:0:3}), fix the vars with \`clan vars generate\` first"
    fi

    local new_hash="$hash"
    if [[ "$hash" != "$yescrypt_prefix"* ]]; then
        new_hash="$(printf "%s" "$password" | mkpasswd --stdin --method=yescrypt)"
        if ! verify "$password" "$new_hash"; then
            die "$user_name: the new yescrypt hash does not match the password"
        fi
    fi

    if [ "$stored_password" = "$password" ] && [ "$stored_hash" = "$new_hash" ]; then
        log "$user_name: already migrated"
        return
    fi

    if [ "$stored_password" != "$password" ]; then
        printf "%s" "$password" | encrypt_into "$password_file"
    fi
    if [ "$stored_hash" != "$new_hash" ]; then
        printf "%s" "$new_hash" | encrypt_into "$hash_file"
    fi
    log "$user_name: migrated"
    migrated_users+=("$user_name")
}

# Set the variable named $1 to the value of the sops file $2. A command
# substitution removes all the trailing newlines, thus add a sentinel after
# the value, and remove it.
decrypt() {
    local -n value="$1"
    value="$(sops decrypt "$2"; printf x)"
    value="${value%x}"
}

# Give the password on stdin and the hash in the environment, so that neither
# appears in the arguments of a process.
verify() {
    printf "%s" "$1" | HASH="$2" perl -e '
        my $password = do { local $/; <STDIN> };
        exit(crypt($password, $ENV{HASH}) eq $ENV{HASH} ? 0 : 1);
    '
}

# Replace the value of a sops file with stdin. The file keeps its recipients.
encrypt_into() {
    jq --raw-input --slurp . | sops set --value-stdin "$1" '["data"]'
}

commit() {
    if [ "${#migrated_users[@]}" -eq 0 ]; then
        log "no change, nothing to commit"
        return
    fi
    git add -- "$generator_dir"
    git commit --quiet -m "vars: rehash the user passwords with yescrypt" -m \
"Remove the trailing newline of the passwords and of the hashes, which the
generator did not mean to write." -- "$generator_dir"
    log "committed the migration of ${#migrated_users[@]} user(s)"
}

main "$@"
