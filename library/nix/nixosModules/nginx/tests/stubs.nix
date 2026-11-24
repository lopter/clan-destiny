# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The nginx module sets these under `mkIf hasCertbotDomains`, the modules
# that declare them need Vault and clan-core.
{ lib, ... }:
{
  options.clan.core.vars.generators = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
  };
  options.clan-destiny.certbot-vault-agents = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
  };
}
