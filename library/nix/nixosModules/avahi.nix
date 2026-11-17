# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  services.avahi = {
    enable = true;
    openFirewall = true;
    nssmdns4 = true;
    settings.publish = {
      disable-publishing = false;
      publish-domain = true;
      publish-addresses = true;
    };
  };
}
