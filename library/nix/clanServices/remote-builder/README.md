<!--
SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>

SPDX-License-Identifier: GPL-3.0-only
-->

# remote-builder

Runs Nix builds on the `server` machines of an instance on behalf of its
`client` machines.

The builder's capabilities (`systems`, `supportedFeatures`, `maxJobs`, and an
optional `sshHostname` override) are declared once, on the server's settings;
every client derives its `nix.buildMachines` entry, an ssh match block, and a
per-pair SSH keypair (a shared clan var) from them. The server collects each
pair's public key into the `nix-builder` user's `authorizedKeys`.

A client can override a builder's advertised capabilities for itself, via
`roles.client.machines.<client>.settings.overrides.<server>`. Any field left
null inherits the server's value; a non-null `systems`, `supportedFeatures`, or
`maxJobs` replaces it in that client's `nix.buildMachines` entry only. This is
how a native `aarch64-linux` client keeps `aarch64-linux` builds local instead
of offloading them to a builder that only emulates that system via binfmt.

Clients can be NixOS or darwin machines; servers must be NixOS machines (the
server role emits no darwinModule).
