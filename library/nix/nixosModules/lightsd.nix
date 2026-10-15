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

  # lifx protocol port, lightsd binds it on INADDR_ANY and has no option to
  # bind it anywhere else, so lightsd owns udp/56700 in the network namespace.
  lifxPort = 56700;

  # Setup an unix socket so that the machine running lightsd can talk to it
  # since it won't be able to do so over the macvlan interfaces.
  runtimeDir = namespace;
  socketPath = "/run/${runtimeDir}/socket";

  userName = namespace;
  groupName = namespace;

  # A macvlan interface is created in the host network namespace and moved
  # afterwards, so its name has to be free in the host too. `mv-<parent>` is
  # taken: that is how containers.nix names the macvlan of a container.
  networkDevice = name: "mv-${namespace}-${name}";

  # IFNAMSIZ in <linux/if.h> is 16, and it counts the terminating NUL.
  maxDeviceNameLength = 15;

  networkAddress = net: builtins.head (lib.splitString "/" net.address);

  networkMacAddress =
    net:
    mkLocalVirtualMac {
      hostname = "${namespace}.${config.networking.hostName}";
      ifname = net.parentInterface;
    };

  parentInterfaces = lib.mapAttrsToList (_: net: net.parentInterface) cfg.networks;

  parentDevices = map (
    ifname: "sys-subsystem-net-devices-${utils.escapeSystemdPath ifname}.device"
  ) parentInterfaces;

  discoveryNetworks = lib.filterAttrs (_: net: net.discovery) cfg.networks;
  discoveryNames = builtins.attrNames discoveryNetworks;
  listenNetworks = lib.filterAttrs (_: net: net.listen) cfg.networks;

  networkModule = {
    options = {
      parentInterface = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = ''
          The interface of the segment this network attaches to. The module
          creates a macvlan interface on it, and moves that interface into
          lightsd's network namespace.

          A macvlan child and its parent interface cannot exchange traffic, so
          this machine cannot reach lightsd over this segment. From the machine
          itself, use the unix socket at ${socketPath} instead.

          Two networks cannot share a parent interface: the MAC address of
          the macvlan interface is derived from the name of its parent.
        '';
        example = "enp1s0";
      };

      address = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = ''
          The IPv4 address, in CIDR notation, of the macvlan interface of
          this network.

          The address is static: the namespace runs no DHCP client, and it has
          no writable file system to keep a lease in. Reserve this address for
          the MAC address that the module derives, or keep it out of the DHCP
          pool of the segment.

          The namespace gets no default route and no firewall. An address off
          this segment has no route back, so the segment itself is the access
          control for a daemon that has none of its own.
        '';
        example = "192.0.2.10/24";
      };

      discovery = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Send the LIFX discovery broadcast on this network. Exactly one
          network carries it, and it is the segment the bulbs are on.

          Discovery is an IPv4 broadcast, and a broadcast does not cross a
          VLAN: a bulb on any other segment stays invisible to lightsd.
        '';
      };

      listen = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Answer JSON-RPC on the address of this network, on `port`. A
          network that leaves this off carries no listener, and nothing on
          that segment can drive lightsd.

          The unix socket at ${socketPath} answers whatever the networks do.
        '';
      };
    };
  };
in
{
  options.clan-destiny.lightsd = {
    enable = lib.mkEnableOption "lightsd, in a network namespace of its own";

    networks = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule networkModule);
      default = { };
      description = ''
        The segments lightsd attaches to, one macvlan interface each, in a
        network namespace that holds nothing else. The attribute name names
        that interface inside the namespace: `mv-${namespace}-<name>`.

        Exactly one network sets `discovery`, and it is the segment the bulbs
        are on. The networks that set `listen` are the segments that clients
        drive lightsd from. One network can do both.
      '';
      example = lib.literalExpression ''
        {
          lan = {
            parentInterface = "enp1s0";
            address = "192.0.2.10/24";
            listen = true;
          };
          iot = {
            parentInterface = "enp1s0.3";
            address = "198.51.100.10/26";
            discovery = true;
          };
        }
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      description = ''
        The TCP port where lightsd answers JSON-RPC, on the address of every
        network that sets `listen`. Choose your own.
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
    assertions = [
      {
        assertion = cfg.networks != { };
        message =
          "clan-destiny.lightsd.networks is empty: lightsd has no interface to find the bulbs "
          + "on. Declare at least the network of the segment the bulbs are on, with "
          + "`discovery = true`.";
      }
      {
        assertion = builtins.length discoveryNames == 1;
        message =
          "clan-destiny.lightsd.networks needs exactly one network with `discovery = true`, the "
          + "segment the bulbs are on. It has "
          + (
            if discoveryNames == [ ] then
              "none."
            else
              "${toString (builtins.length discoveryNames)}: ${lib.concatStringsSep ", " discoveryNames}."
          );
      }
      {
        assertion = lib.length (lib.unique parentInterfaces) == lib.length parentInterfaces;
        message =
          "clan-destiny.lightsd.networks has more than one network on the same `parentInterface`, "
          + "out of ${lib.concatStringsSep ", " parentInterfaces}. The MAC address of a macvlan "
          + "interface is derived from the name of its parent, so those networks would come up "
          + "with the same address. Use one network per segment: a network can both listen and "
          + "discover.";
      }
    ]
    ++ lib.mapAttrsToList (name: _: {
      assertion = builtins.stringLength (networkDevice name) <= maxDeviceNameLength;
      message =
        "clan-destiny.lightsd.networks.${name} names the interface `${networkDevice name}`, "
        + "which is "
        + "${toString (builtins.stringLength (networkDevice name))} characters long and the kernel "
        + "allows ${toString maxDeviceNameLength}. Use a shorter attribute name.";
    }) cfg.networks;

    users.groups.${groupName} = { };
    users.users.${userName} = {
      isSystemUser = true;
      description = "lightsd daemon";
      group = groupName;
    };

    systemd.services.${namespaceUnit} = {
      description = "Network namespace for lightsd";
      # A macvlan interface cannot exist before its
      # parent interface does, and it dies with it:
      wantedBy = [ "multi-user.target" ] ++ parentDevices;
      bindsTo = parentDevices;
      after = parentDevices;
      path = [
        pkgs.iproute2
        pkgs.procps
      ];
      # This unit gets no file system and no namespace sandboxing: `ip netns
      # add` bind-mounts the namespace file under /run/netns, and that mount
      # has to stay visible to the rest of the system, lightsd.service
      # included.
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script =
        let
          addNetwork = name: net: ''
            ip link add link ${net.parentInterface} name ${networkDevice name} type macvlan mode bridge
            ip link set dev ${networkDevice name} netns ${namespace}

            ip -n ${namespace} link set dev ${networkDevice name} address ${networkMacAddress net}
            ip -n ${namespace} address add ${net.address} dev ${networkDevice name}
            ip -n ${namespace} link set dev ${networkDevice name} up
          '';
          # lightsd discovers bulbs by sending to 255.255.255.255, on no
          # interface in particular: it asks getifaddrs(3) for the list of the
          # interfaces, the AF_NETLINK socket that call needs is denied to it
          # (see RestrictAddressFamilies= in lightsd.service), and it falls
          # back on the limited broadcast. This route is both what carries that
          # fallback, and what picks the one network it leaves on: the namespace
          # has no default route, so without it a route lookup for the limited
          # broadcast matches nothing and the send fails with ENETUNREACH. It
          # is the route that the kernel installs by itself for the broadcast
          # address of a subnet, written for 255.255.255.255 instead:
          addDiscoveryRoute = name: net: ''
            ip -n ${namespace} route add table local \
              broadcast 255.255.255.255 dev ${networkDevice name} scope link src ${networkAddress net}
          '';
        in
        lib.concatStringsSep "\n" (
          [
            ''
              # A kill of this unit leaves the namespace behind:
              ip netns delete ${namespace} 2>/dev/null || true

              ip netns add ${namespace}

              # lightsd is restricted to AF_INET and AF_UNIX so disable ipv6
              # entirely rather than letting the kernel set it up.
              ip netns exec ${namespace} sysctl -q -w net.ipv6.conf.all.disable_ipv6=1
              ip netns exec ${namespace} sysctl -q -w net.ipv6.conf.default.disable_ipv6=1
            ''
          ]
          ++ lib.mapAttrsToList addNetwork cfg.networks
          ++ lib.mapAttrsToList addDiscoveryRoute discoveryNetworks
        );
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
        ExecStart = lib.concatStringsSep " " (
          [
            (lib.getExe' pkgs.lightsd "lightsd")
            # journald timestamps every entry it stores, and `-t` keeps lightsd
            # from writing a second timestamp into the message itself:
            "-t"
            "-v ${cfg.verbosity}"
          ]
          ++ lib.mapAttrsToList (_: net: "-l ${networkAddress net}:${toString cfg.port}") listenNetworks
          ++ [ "-s ${socketPath}" ]
        );
        Restart = "on-failure";
        RestartSec = "5s";

        # lightsd lists the interfaces with getifaddrs(3), which opens an
        # AF_NETLINK socket, and RestrictAddressFamilies= below denies that
        # family: the call fails with EAFNOSUPPORT and lightsd falls back on
        # the limited broadcast, with a warning, on every discovery round. The
        # fallback is what the broadcast route of ${namespaceUnit} is for, and
        # it is also what keeps the discovery broadcast on the one network
        # that carries that route, so the warning carries no information here.
        # lightsd keeps writing the entries and journald drops them.
        LogFilterPatterns = "~can't fetch the list of network interfaces";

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
        # listeners and the unix socket above, and nothing else. The journal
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
