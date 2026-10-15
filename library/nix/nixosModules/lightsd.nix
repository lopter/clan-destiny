# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

{
  config,
  lib,
  pkgs,
  self,
  utils,
  ...
}:
let
  inherit (self.lib) mkLocalVirtualMac;

  cfg = config.clan-destiny.lightsd;

  namespace = "lightsd";
  namespaceUnit = "netns-${namespace}";
  # `ip netns add` writes the namespace file under /var/run/netns, and /var/run
  # is a symlink to /run.
  namespacePath = "/run/netns/${namespace}";
  linkName = "mv-${namespace}";

  # lifx protocol port, lightsd binds it on INADDR_ANY and has no option to
  # bind it anywhere else, so lightsd owns udp/56700 in the network namespace.
  lifxPort = 56700;

  # Setup an unix socket so that the machine running lightsd can talk to it
  # since it won't be able to do so over the macvlan interface.
  runtimeDir = namespace;
  socketPath = "/run/${runtimeDir}/socket";

  userName = namespace;
  groupName = namespace;

  listenAddr = "0.0.0.0";

  interfaceAddr = builtins.head (lib.splitString "/" cfg.address);

  macAddress = mkLocalVirtualMac {
    hostname = "${namespace}.${config.networking.hostName}";
    ifname = cfg.parentInterface;
  };

  parentDevice = "sys-subsystem-net-devices-${utils.escapeSystemdPath cfg.parentInterface}.device";
in
{
  options.clan-destiny.lightsd = {
    enable = lib.mkEnableOption "lightsd, in a network namespace of its own";

    parentInterface = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        The interface of the segment the LIFX bulbs are on. The module attaches
        a macvlan interface to it, and moves that interface into lightsd's
        network namespace.

        Bulb discovery is an IPv4 broadcast on this segment, and a broadcast
        does not cross a VLAN: a bulb on another VLAN stays invisible to
        lightsd.

        A macvlan child and its parent interface cannot exchange traffic, so
        this machine cannot reach lightsd over the LAN. From the machine
        itself, use the unix socket at ${socketPath} instead.
      '';
      example = "enp1s0";
    };

    address = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = ''
        The IPv4 address, in CIDR notation, of lightsd's macvlan interface.
        Clients on the LAN reach lightsd here.

        The address is static: the namespace runs no DHCP client, and it has no
        writable file system to keep a lease in. Reserve this address for the
        MAC address that the module derives, or keep it out of the DHCP pool of
        the segment.

        The namespace gets no default route and no firewall. An address off
        this segment has no route back, so the segment itself is the access
        control for a daemon that has none of its own.
      '';
      example = "192.0.2.10/24";
    };

    port = lib.mkOption {
      type = lib.types.port;
      description = ''
        The TCP port where lightsd answers JSON-RPC, on `address`. Choose your
        own.
      '';
    };

    verbosity = lib.mkOption {
      type = lib.types.enum [
        "debug"
        "info"
        "warning"
        "error"
      ];
      default = "warning";
      description = ''
        The log level that lightsd runs with. At `info` lightsd logs every
        listener it opens and every gateway it discovers, which is what a
        bring-up or a discovery problem needs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${groupName} = { };
    users.users.${userName} = {
      isSystemUser = true;
      description = "lightsd daemon";
      group = groupName;
    };

    systemd.services.${namespaceUnit} = {
      description = "Network namespace for lightsd";
      # The macvlan interface cannot exist before its
      # parent interface does, and it dies with it:
      wantedBy = [
        "multi-user.target"
        parentDevice
      ];
      bindsTo = [ parentDevice ];
      after = [ parentDevice ];
      path = [ pkgs.iproute2 ];
      # This unit gets no file system and no namespace sandboxing: `ip netns
      # add` bind-mounts the namespace file under /run/netns, and that mount
      # has to stay visible to the rest of the system, lightsd.service
      # included.
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        # A kill of this unit leaves the namespace behind:
        ip netns delete ${namespace} 2>/dev/null || true

        ip netns add ${namespace}
        ip link add link ${cfg.parentInterface} name ${linkName} type macvlan mode bridge
        ip link set dev ${linkName} netns ${namespace}

        ip -n ${namespace} link set dev ${linkName} address ${macAddress}
        ip -n ${namespace} address add ${cfg.address} dev ${linkName}
        ip -n ${namespace} link set dev ${linkName} up

        # lightsd discovers bulbs by sending to 255.255.255.255. The namespace
        # has no default route, so a route lookup for the limited broadcast
        # matches nothing and the send fails with ENETUNREACH. This is the
        # route that the kernel installs by itself for the broadcast address of
        # a subnet, written for 255.255.255.255 instead:
        ip -n ${namespace} route add table local \
          broadcast 255.255.255.255 dev ${linkName} scope link src ${interfaceAddr}
      '';
      postStop = ''
        ip netns delete ${namespace} || true
      '';
    };

    systemd.services.lightsd = {
      description = "LIFX WiFi smart bulbs control service";
      wantedBy = [ "multi-user.target" ];
      # Not `requires`: lightsd holds its sockets in that namespace, so it has
      # to go away with it, and to come back when it is built again.
      bindsTo = [ "${namespaceUnit}.service" ];
      after = [ "${namespaceUnit}.service" ];
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe' pkgs.lightsd "lightsd")
          # journald timestamps every entry it stores, and `-t` keeps lightsd
          # from writing a second timestamp into the message itself:
          "-t"
          "-v ${cfg.verbosity}"
          "-l ${listenAddr}:${toString cfg.port}"
          "-s ${socketPath}"
        ];
        Restart = "on-failure";
        RestartSec = "5s";

        NetworkNamespacePath = namespacePath;

        # lightsd keeps no state: no file, no directory, no secret. It gets an
        # unprivileged identity and an empty root with its own closure bound
        # into it. /dev/urandom, which lightsd reads at startup, comes from
        # PrivateDevices.
        User = userName;
        Group = groupName;
        # Both of these come for free with DynamicUser, which this unit does
        # not use:
        PrivateTmp = true;
        RemoveIPC = true;
        TemporaryFileSystem = [ "/" ];
        BindReadOnlyPaths = [ "/nix/store" ];
        # The empty root hides /run, but a runtime directory is a bind mount,
        # and systemd creates a missing destination for one, so the socket that
        # lightsd creates in here is the same inode as ${socketPath} on the
        # host. The directory belongs to ${userName}:${groupName}, and lightsd
        # chmods the socket to 0770 once it binds it, so the mode here is what
        # lets a member of ${groupName} reach that socket.
        RuntimeDirectory = runtimeDir;
        RuntimeDirectoryMode = "0750";
        PrivateDevices = true;
        PrivateIPC = true;
        ProtectClock = true;
        ProtectControlGroups = "strict";
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        ProtectSystem = "strict";
        UMask = "0077";

        # lightsd opens the LIFX socket, one socket per bulb, the JSON-RPC
        # listener and the unix socket above, and nothing else. The journal
        # needs no address family here, because systemd connects the stdout
        # socket itself and passes the descriptor.
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_UNIX"
        ];
        # The two ports lightsd is meant to own. The per-bulb sockets only
        # connect(), so no rule has to cover them, and the unix socket is not
        # covered either: these rules are cgroup/bind4 and cgroup/bind6 hooks,
        # which also means they hold inside the network namespace.
        SocketBindDeny = [ "any" ];
        SocketBindAllow = [
          "ipv4:tcp:${toString cfg.port}"
          "ipv4:udp:${toString lifxPort}"
        ];

        AmbientCapabilities = [ "" ];
        CapabilityBoundingSet = [ "" ];
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "~@resources"
        ];

        # A ceiling on what a bug in the parser can consume. lightsd runs one
        # process and one thread, and it forks nothing in the foreground.
        LimitCORE = 0;
        LimitNOFILE = 1024;
        MemoryMax = "64M";
        TasksMax = 2;
      };
    };
  };
}
