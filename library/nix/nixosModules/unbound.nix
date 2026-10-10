# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ ... }:
{
  services.unbound = {
    settings.server = {
      num-threads = 1;
      so-reuseport = "yes";
      prefetch = "yes";
      harden-glue = "yes";
      harden-short-bufsize = "yes";
      harden-large-queries = "yes";
      harden-dnssec-stripped = "yes";
      edns-buffer-size = 1232;
      msg-cache-size = "8m";
      msg-cache-slabs = 4;
      rrset-cache-size = "16m";
      rrset-cache-slabs = 4;
      infra-cache-slabs = 4;
      private-address = [
        "10.0.0.0/8"
        "100.64.0.0/10"
        "127.0.0.0/8"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "::1/128"
        "fc00::/7" # Unique Local Addresses (private ipv6 networks)
        "fe80::/10" # Link Local Addresses (link-local/stateless address autoconfiguration)
        # RFC6303 4.2
        "192.0.2.0/24"
        "198.51.100.0/24"
        "203.0.113.0/24"
        "255.255.255.255/32"
        "2001:db8::/32"
      ];
      private-domain = [
        "kalessin.fr"
        "lightsd.io"
      ];
    };
  };
}
