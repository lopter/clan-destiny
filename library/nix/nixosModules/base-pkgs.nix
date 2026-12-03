# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{ pkgs, config, ... }:
{
  environment.systemPackages =
    with pkgs;
    [
      acl
      alacritty.terminfo
      attr
      # Note bcc + bpftrace is quite heavy: almost 2G
      bcc
      bpftrace
      bridge-utils
      btop
      curl
      e2fsprogs # chattr
      fd
      file
      findutils # xargs
      git
      gptfdisk
      htop
      iftop
      inetutils
      iperf
      iptables
      jq
      libcap_ng
      lsof
      mdadm
      mosh
      mtr
      neovim
      netcat-openbsd
      nmap
      openssh
      openssl
      pciutils
      picocom
      psmisc
      python3
      ripgrep
      rsync
      strace
      sysstat
      tcpdump
      tmux
      tree
      usbutils
      yq
    ]
    ++ lib.optionals config.powerManagement.powertop.enable [ powertop lm_sensors ];
}
