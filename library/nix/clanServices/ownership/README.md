<!--
SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>

SPDX-License-Identifier: GPL-3.0-only
-->

# clan-destiny/ownership

Records, for each machine, who owns it, which signing policies it accepts a
closure from, and the nix system double it is built for.

The service declares the role interface and emits no module.
`library/nix/ci/ownership.nix` reads the settings through
`library/nix/inventory.nix` and builds the fleet-wide table from them. Read
the table from `self.lib.ci.ownership`.

Every machine of the clan takes the `machine` role. A machine that is not
deployed to still needs a row, because the buildbot master and the vars gate
read every machine.

A machine has no other settings here. Its zone comes from its name, and its
deploy target comes from the known-hosts table of `typed-tags`.
