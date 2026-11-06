# SPDX-FileCopyrightText: 2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

# The buildbot master: the process that orchestrates the pipeline. It enforces
# nothing. If it is compromised, the git server, the signer and the deploy
# agent of each target still enforce the policy.
#
# The configuration code gets its settings as one JSON file, which one
# environment variable names. `clan_destiny.buildbot.master.settings` and the
# `settings` module of the codebase read it, as pydantic models with
# `extra="forbid"`. `writeConfig` runs `validate-config`, so an unknown or
# missing field fails the build.
#
# The session lifetime, the log horizon and the two timeouts of the latent
# worker are constants of the Python code, not settings.
#
# A secret is given as a path, never as a value. A value is visible in the
# environment of the process and in the properties of the unit.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.clan-destiny.ci.buildbot-master;
  ownership = self.lib.ci.ownership;
  cfgSigner = config.lib.clan-destiny.ci-clan-signer;
  cfgEvaluator = config.lib.clan-destiny.ci-clan-evaluator;
  cfgBuildbotWorker = config.lib.clan-destiny.ci-buildbot-worker;
  inherit (config.lib.clan-destiny.ci-deploy-keys) mkKeyGenerator;
  nixGrpcStore = config.lib.clan-destiny.nix-grpc-store;
  cfgNixGrpcStore = config.clan-destiny.nix-grpc-store;
  inherit (config.lib.clan-destiny) ports typed-tags usergroups;
  generators = self.lib.ci.generators;
  inherit (config.clan-destiny.typed-tags) interfacesByRole knownHosts;
  inherit (config.networking) hostName;
  inherit (pkgs.stdenv.hostPlatform) system;
  destiny-core' = self.inputs.destiny-core.packages.${system};

  user = "buildbot-master";
  runtimeDir = "buildbot-master";

  # A filesystem socket, not a port. Only nginx can reach it, so only nginx can
  # give the identity header. The package creates the socket and sets its
  # mode.
  wwwSocket = "/run/${runtimeDir}/www.sock";

  buildbotMasterVars = config.clan.core.vars.generators.clan-destiny-buildbot-master;
  buildbotWorkerVars =
    config.clan.core.vars.generators.${generators.buildbotWorkerPassword cfg.worker.host};
  buildbotChangeSourceVars = config.clan.core.vars.generators.${generators.buildbotChangeSource};
  deployActivateKeyVars = config.clan.core.vars.generators.${generators.deployActivateKey};

  # The worker module deploys these keys on the build host. Their paths come
  # from the shared secret directory of this host, so they agree with it.
  sharedSecretsDir = dirOf (dirOf deployActivateKeyVars.files.privateKey.path);
  workerDeployIdentity = "${sharedSecretsDir}/${generators.deployRegisterRootKey}/privateKey";
  workerSignerIdentity = "${sharedSecretsDir}/${generators.signerSignRequestKey}/privateKey";

  databaseName = user;
  # Peer authentication on the unix socket, so there is no password and no
  # user. Give the socket directory as the `host` query parameter: SQLAlchemy
  # does not decode a percent-encoded host.
  dbUrl = "postgresql+psycopg2:///${databaseName}?host=/run/postgresql";

  # The name that ssh connects to. The generated known_hosts file must carry
  # it, because the host key check is strict. There is no fallback to the
  # machine name, which has no host key entry. An assertion below reports the
  # machines without an `endPoint`.
  targetOf = machine: knownHosts.${machine}.endPoint;

  zoneRow =
    zone:
    let
      receiver = ownership.receiverOfZone zone;
    in
    {
      inherit receiver;
      # The full store URI, so that only Nix knows the port and the
      # certificate authority of the receiver.
      store = "grpc://${targetOf receiver}:${toString ports.nixGrpc}?ca-cert=${nixGrpcStore.caCertPath}";
    };

  machineRow = machine: {
    zone = ownership.zoneOf machine;
    target = targetOf machine;
    system = ownership.systemOf machine;
    owner = ownership.ownerOf machine;
    # True when the clan builds the machine. Every machine gets a row.
    buildable = lib.elem machine ownership.buildableMachines;
  };

  ownershipTable = pkgs.writeText "clan-destiny-buildbot-ownership.json" (
    builtins.toJSON {
      zones = lib.genAttrs ownership.zones zoneRow;
      machines = lib.genAttrs ownership.machines machineRow;
    }
  );

  # The signing-policy table tells the master which references to sign, and
  # for which machines. The signer does not trust it: it matches the reference
  # against its own table. No row names the signer or a key file.
  policyRow = policy: {
    name = policy;
    inherit (ownership.byPolicy.${policy}) refRule machines;
    # Only for the build report: nothing compares them with a signature. The
    # live versions, oldest first, in the order of the table of the signer.
    keyNames = map (ownership.keyNameOf policy) (ownership.liveVersionsOf policy);
  };

  # The policies that reach a machine, as in the table of the signer.
  signingPoliciesTable = pkgs.writeText "clan-destiny-buildbot-signing-policies.json" (
    builtins.toJSON { policies = map policyRow ownership.signedPolicies; }
  );

  # The settings of the clan-destiny codebase, which name the machines. They
  # are in their own file, so that a new codebase adds a file and does not
  # change the schema of the master.
  codebaseSettings = {
    inherit (ownership) repository;
    tables = {
      ownershipPath = ownershipTable;
      signingPoliciesPath = signingPoliciesTable;
    };
    services = {
      # Evaluation belongs to no policy, so the evaluator is not in the
      # signing-policy table.
      evaluatorSocketPath = cfgEvaluator.socketPath;
      # From the constants of the evaluator, so that the deadlines agree.
      evaluatorClientTimeoutSec = cfgEvaluator.timeouts.clientTimeoutSec;
      evaluatorStepMaxTimeSec = cfgEvaluator.timeouts.stepMaxTimeSec;
    };
    # The sign step runs on the build host, so the key and the known hosts
    # file are those of the build host.
    signer = {
      host = targetOf cfg.signer.host;
      inherit (cfgSigner) user;
      identityPath = workerSignerIdentity;
      knownHostsPath = cfg.ssh.workerKnownHostsPath;
    };
    deploy = {
      master = {
        identityPath = deployActivateKeyVars.files.privateKey.path;
        knownHostsPath = cfg.ssh.masterKnownHostsPath;
      };
      worker = {
        identityPath = workerDeployIdentity;
        knownHostsPath = cfg.ssh.workerKnownHostsPath;
      };
    }
    # The step deadlines, only when they are set. Else the defaults of the
    # package apply.
    // lib.filterAttrs (_: value: value != null) {
      inherit (cfg.deploy)
        copyMaxTimeSec
        activateMaxTimeSec
        registerRootMaxTimeSec
        addSignaturesMaxTimeSec
        probeMaxTimeSec
        ;
    };
  };

  codebaseSettingsFile = pkgs.writeText "clan-destiny-buildbot-codebase.json" (
    builtins.toJSON codebaseSettings
  );

  masterSettings = {
    web = {
      url = cfg.buildbotUrl;
      socketPath = wwwSocket;
      inherit authHeader;
      inherit (cfg)
        title
        titleUrl
        allowAnonymousRead
        emailDomain
        ;
    };
    database.url = dbUrl;
    workers = {
      pb = {
        port = cfg.pbPort;
        certChainPath = buildbotMasterVars.files.pbTlsCertChain.path;
        keyPath = buildbotMasterVars.files.pbTlsKey.path;
      };
      local.host = hostName;
      latent = {
        inherit (cfg.worker) host;
        passwordPath = buildbotWorkerVars.files.password.path;
        wakeOnLan = {
          mac = cfg.worker.wakeOnLan.macAddress;
          inherit (cfg.worker.wakeOnLan) interface;
        };
      };
    };
    changeSource.passwordPath = buildbotChangeSourceVars.files.password.path;
    # The key is the codebase name that the changes and the schedulers use.
    codebases."clan-destiny" = codebaseSettingsFile;
  };

  # A settings file that the models refuse fails the build, not the start of
  # the master. `validate-config` builds the whole configuration, so it also
  # checks the codebase file and the two tables that it names. Thus these
  # files are store paths.
  #
  # It does not look at the files, because a nix build has no secrets. The
  # command comes from `configPackage`, not from buildbot.
  settingsFile = cfg.configPackage.writeConfig {
    name = "clan-destiny-buildbot-master.json";
    config = masterSettings;
  };

  # The commands of the master, for the operator on this host. The wrapper
  # gives the settings of the running unit. `--settings` overrides them.
  operatorCommand = pkgs.writeShellApplication {
    name = "clan-destiny-buildbot-master";
    text = ''
      export CLAN_DESTINY_BUILDBOT_MASTER_SETTINGS=${settingsFile}
      exec ${cfg.configPackage}/bin/clan-destiny-buildbot-master "$@"
    '';
  };

  masterCfg = pkgs.writeText "clan-destiny-buildbot-master.cfg" ''
    import clan_destiny.buildbot.master.config

    BuildmasterConfig = clan_destiny.buildbot.master.config.initialize()
  '';

  certsDir = config.clan-destiny.nginx.certsDirectory;
  certDir = "${certsDir}/${cfg.domain}";

  # The websocket stays open as long as the page. The default timeouts would
  # close it when the browser is idle. The master pings within this time.
  streamTimeouts = ''
    proxy_read_timeout ${toString cfg.streamTimeoutSec}s;
    proxy_send_timeout ${toString cfg.streamTimeoutSec}s;
  '';

  # The origin of the interface, which a browser sends as `Origin` in a
  # websocket handshake.
  origin = "https://${cfg.domain}";

  # The header in which nginx gives the authenticated user name. nginx and the
  # master must use the same name, so it is not an option.
  #
  # Keep the dash. `underscores_in_headers` is off, so nginx drops an inbound
  # header with an underscore, and the guard of the virtual host would never
  # see it.
  authHeader = "X-Forwarded-User";

  # The name of the buildbot session cookie when the request does not use TLS.
  # Behind the socket, no request uses TLS.
  sessionCookie = "TWISTED_SESSION";

  # A `proxy_set_header` replaces the inbound header of the client. A level
  # that declares a `proxy_set_header` inherits none from the level above, and
  # `proxyWebsockets` declares two. Thus each location that proxies declares
  # all the headers itself.
  #
  # `$remote_user` is not proof of authentication: nginx decodes it from the
  # `Authorization: Basic` header of the client. Use it only in a location that
  # runs the authentication module. The other locations set an empty value,
  # and nginx then sends no header.
  #
  # Clear `Authorization` everywhere. It carries the password of the login,
  # which is the same on every machine of the clan, and the master needs only
  # the name.
  #
  # Set `X-Forwarded-For` to the value of nginx, so that no reader gets the
  # value of the client.
  proxyHeaders = user: ''
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header Authorization "";
    proxy_set_header ${authHeader} ${user};
  '';

  proxyToSocket = ''
    proxy_pass http://unix:${wwwSocket};
    ${proxyHeaders "\"\""}
  '';

  proxyToSocketAuthenticated = ''
    proxy_pass http://unix:${wwwSocket};
    ${proxyHeaders "$remote_user"}
  '';

  authenticate = ''
    auth_pam              "${cfg.domain}";
    auth_pam_service_name "${cfg.pamService}";

    limit_req zone=buildbot_login burst=5 nodelay;
  '';

  listenOn =
    addresses:
    lib.concatMap (addr: [
      {
        inherit addr;
        port = 443;
        ssl = true;
      }
      {
        inherit addr;
        port = 80;
      }
    ]) addresses;

  # The tally directory of the lockout counter, one for each service. The nginx
  # worker writes it, not root. A separate counter also keeps an attempt on
  # another service from locking out this one.
  faillockDir = "/run/faillock-${cfg.pamService}";

  faillockOptions =
    "dir=${faillockDir} "
    + "deny=${toString cfg.faillock.deny} "
    + "unlock_time=${toString cfg.faillock.unlockTimeSec}";

  # Use `[success=1 default=bad]`, not `sufficient`, on the password module.
  # `sufficient` ends the stack on success and skips `authsucc`, so a
  # successful login would not clear the tally. This is the stack of
  # pam_faillock(8).
  pamStack = ''
    auth required            ${pkgs.pam}/lib/security/pam_faillock.so preauth ${faillockOptions}
    auth requisite           ${pkgs.pam}/lib/security/pam_succeed_if.so user ingroup ${cfg.loginGroup} quiet
    auth [success=1 default=bad] ${pkgs.pam}/lib/security/pam_unix.so
    auth [default=die]       ${pkgs.pam}/lib/security/pam_faillock.so authfail ${faillockOptions}
    auth sufficient          ${pkgs.pam}/lib/security/pam_faillock.so authsucc ${faillockOptions}
    auth required            ${pkgs.pam}/lib/security/pam_deny.so
    account required         ${pkgs.pam}/lib/security/pam_unix.so
  '';

  # The magic packet is a link-layer broadcast. With the empty fallback, the
  # assertions below report a missing value.
  workerMacAddresses = knownHosts.${cfg.worker.host}.macAddresses or [ ];
  lanInterfaces = interfacesByRole.lan;

  # The two groups of the buildbot roles. Their members are logins, listed in
  # the identity table.
  roleGroups = [
    cfg.loginGroup
    cfg.adminGroup
  ];
  roleGroupOf = name: {
    gid = lib.mkForce usergroups.groups.${name}.gid;
    inherit (usergroups.users.${name}) members;
  };
  # A member without an account on this host is in no group, and PAM refuses
  # it without a reason.
  absentMembers = lib.unique (
    lib.filter (member: !(config.users.users ? ${member})) (
      lib.concatMap (name: usergroups.users.${name}.members) roleGroups
    )
  );

  nginxCanRunPamHelper = !(config.systemd.services.nginx.serviceConfig.NoNewPrivileges or true);
  nginxCanReadShadow = lib.elem "shadow" (config.users.users.nginx.extraGroups or [ ]);

  # Every host that the master connects to, or gives as a target: each
  # machine of the table, and each zone receiver. Only the assertions read the
  # fallbacks below.
  dialledHosts = lib.unique (ownership.machines ++ ownership.receivers);

  # `endPoint` is null when no name is given.
  endPointOf = host: (knownHosts.${host} or { }).endPoint or null;

  hostsWithNoEndPoint = lib.filter (host: endPointOf host == null) dialledHosts;

  # A target whose name is not in its own host key entry fails every
  # deployment with a host key error.
  unverifiableTargets = lib.filter (
    host: !(lib.elem (targetOf host) (knownHosts.${host}.hostNames or [ ]))
  ) (lib.subtractLists hostsWithNoEndPoint dialledHosts);
in
{
  options.clan-destiny.ci.buildbot-master = {
    enable = lib.mkEnableOption "the clan-destiny buildbot master";

    package = lib.mkOption {
      description = ''
        The buildbot package of the master, without plugins. The configuration
        package depends on the same package as a Python module, thus the Python
        environment of the master contains it once. Do not use
        `buildbot-full`: it links the files of the application build, which is
        a different store path, and the environment refuses the conflict.
      '';
      type = lib.types.package;
      default = pkgs.buildbot;
      defaultText = lib.literalExpression "pkgs.buildbot";
    };

    plugins = lib.mkOption {
      description = ''
        The web plugins of the master. buildbot finds the web interface
        through an entry point group, and the configuration package registers
        none. `initialize()` enables the waterfall, console and grid views.
      '';
      type = with lib.types; listOf package;
      default = with pkgs.buildbot-plugins; [
        www
        waterfall-view
        console-view
        grid-view
      ];
      defaultText = lib.literalExpression ''
        with pkgs.buildbot-plugins; [ www waterfall-view console-view grid-view ]
      '';
    };

    configPackage = lib.mkOption {
      description = ''
        The Python package that contains `initialize()`. The generated
        `master.cfg` calls it, so `buildbot checkconfig` still works.
      '';
      type = lib.types.package;
      default = destiny-core'.buildbot-master;
      defaultText = lib.literalMD "the master package from destiny-core";
    };

    domain = lib.mkOption {
      description = "The domain name of the web interface.";
      type = lib.types.nonEmptyStr;
    };

    buildbotUrl = lib.mkOption {
      description = ''
        The URL of the web interface, for the links of the frontend and the
        reporters, and for the origin check.
      '';
      type = lib.types.nonEmptyStr;
      default = "https://${cfg.domain}/";
      defaultText = lib.literalMD "`https://<domain>/`";
    };

    title = lib.mkOption {
      description = "The title of the web interface.";
      type = lib.types.nonEmptyStr;
      default = "clan-destiny";
    };

    titleUrl = lib.mkOption {
      description = "The link of the title.";
      type = lib.types.nonEmptyStr;
      default = cfg.buildbotUrl;
      defaultText = lib.literalMD "the web interface itself";
    };

    emailDomain = lib.mkOption {
      description = ''
        The domain of the email address of each user, `<login>@<domain>`. The
        owner roles compare email addresses, so without it they never match.
      '';
      type = lib.types.nonEmptyStr;
      default = lib.concatStringsSep "." (lib.tail (lib.splitString "." cfg.domain));
      defaultText = lib.literalMD "the parent domain of `domain`";
    };

    allowAnonymousRead = lib.mkOption {
      description = ''
        Let an unauthenticated request read.
      '';
      type = lib.types.bool;
      default = false;
    };

    listenAddresses = lib.mkOption {
      description = ''
        The addresses of the virtual host: the tailnet addresses of this host
        only. buildbot decides what each user can do.
      '';
      type = with lib.types; listOf nonEmptyStr;
    };

    pbPort = lib.mkOption {
      description = ''
        The port of the worker listener. The firewall opens it on the
        interfaces of `interfaceRole`, and loopback.
      '';
      type = lib.types.port;
      default = ports.buildbot.master.pbTLS;
      defaultText = lib.literalMD "`buildbot.master.pbTLS`";
    };

    interfaceRole = lib.mkOption {
      description = ''
        The typed-tags interface role of the tailnet. The listener binds every
        address, and the firewall opens the port on the interfaces of this role
        only.

        A listener on the tailnet address fails when it starts before
        `tailscaled`. Also, the gitolite hook on this host connects over
        loopback. The firewall accepts all traffic on `lo`.
      '';
      type = lib.types.nonEmptyStr;
    };

    pamService = lib.mkOption {
      description = ''
        The name of the PAM service of nginx. It shares no state with the other
        services, so an attempt on another service cannot lock out this one.
      '';
      type = lib.types.nonEmptyStr;
      default = "nginx-buildbot";
    };

    changeSourceGroup = lib.mkOption {
      description = ''
        The group that can read the change-source password. The gitolite
        account is a member.
      '';
      type = lib.types.nonEmptyStr;
      default = "buildbot-change-source";
      readOnly = true;
    };

    loginGroup = lib.mkOption {
      description = ''
        The group that can use buildbot. PAM allows only its members, and its
        role lets them read.
      '';
      type = lib.types.nonEmptyStr;
      default = "buildbot-login";
    };

    adminGroup = lib.mkOption {
      description = ''
        The group of the buildbot administrators. The role is the group name
        without the `buildbot-` prefix.
      '';
      type = lib.types.nonEmptyStr;
      default = "buildbot-admin";
    };

    deploy = {
      copyMaxTimeSec = lib.mkOption {
        description = ''
          The deadline of a copy to a zone cache, in seconds. Null keeps the
          default of the package. The copy has no silence timeout, because the
          receiver reports nothing while it substitutes.
        '';
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
      activateMaxTimeSec = lib.mkOption {
        description = ''
          The deadline of an activation, in seconds. Null keeps the default of
          the package. The step also keeps its silence timeout.
        '';
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
      registerRootMaxTimeSec = lib.mkOption {
        description = ''
          The deadline of a root registration on a zone cache, in seconds.
          Null keeps the default of the package. Make it longer than the ssh
          connect timeout of 10 seconds, so that the ssh error comes first.
          The package refuses a value of 10 or less.
        '';
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
      addSignaturesMaxTimeSec = lib.mkOption {
        description = ''
          The deadline of the step that adds the signatures of the build host
          to the copies of a zone cache, in seconds. Null keeps the default of
          the package. It covers the reads of the two stores and the request.
          Make it longer than the ssh connect timeout of 10 seconds. The
          package refuses a value of 10 or less.
        '';
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
      probeMaxTimeSec = lib.mkOption {
        description = ''
          The deadline of the probe of a target, in seconds. Null keeps the
          default of the package. Make it longer than the ssh connect timeout
          of 10 seconds, so that a target that does not answer shows as
          offline. The package refuses a value of 10 or less.
        '';
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
    };

    streamTimeoutSec = lib.mkOption {
      description = "The read and send timeout of the websocket, in seconds.";
      type = lib.types.ints.positive;
      default = 600;
    };

    loginRate = lib.mkOption {
      description = ''
        The requests per minute on the authenticated location. buildbot has no
        rate limit and no lockout, so this limit and the PAM lockout are the
        only ones.
      '';
      type = lib.types.ints.positive;
      default = 10;
    };

    faillock = {
      deny = lib.mkOption {
        description = "The number of failed attempts that locks an account.";
        type = lib.types.ints.positive;
        default = 5;
      };
      unlockTimeSec = lib.mkOption {
        description = "The duration of a lockout, in seconds.";
        type = lib.types.ints.positive;
        default = 900;
      };
    };

    signer.host = lib.mkOption {
      description = ''
        The machine of the signer. The sign step connects to it from the build
        host, as `clan-signer`, so it must have an `endPoint` in the host key
        table. It must not be the build host.
      '';
      type = lib.types.nonEmptyStr;
    };

    worker = {
      host = lib.mkOption {
        description = ''
          The machine of the latent worker. The worker and its password
          generator have the name of this machine.
        '';
        type = lib.types.nonEmptyStr;
        default = ownership.buildHost;
        defaultText = lib.literalMD "the clan's build host, from the ownership table";
      };
      wakeOnLan = {
        macAddress = lib.mkOption {
          description = ''
            The hardware address of the magic packet. The default is the first
            `macAddresses` entry of the build host in the host key table.
          '';
          type = lib.types.nonEmptyStr;
          default = lib.head workerMacAddresses;
          defaultText = lib.literalMD "the build host's first `macAddresses` entry";
        };
        interface = lib.mkOption {
          description = ''
            The interface for the magic packet, on the local area network.

            The packet goes to `255.255.255.255`, and the route of that address
            can be the tailnet. Thus the socket binds to this interface.
          '';
          type = lib.types.nonEmptyStr;
          default = lib.head lanInterfaces;
          defaultText = lib.literalMD "the first `lan` interface of this host";
        };
      };
    };

    ssh = {
      masterKnownHostsPath = lib.mkOption {
        description = ''
          The known hosts file for the connections of this host to a deploy
          agent. The ssh module writes it from the host key table of the
          fleet.
        '';
        type = lib.types.path;
        default = "/etc/ssh/ssh_known_hosts";
      };
      workerKnownHostsPath = lib.mkOption {
        description = ''
          The known hosts file on the build host, for the steps that run
          there.
        '';
        type = lib.types.path;
        default = "/etc/ssh/ssh_known_hosts";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = absentMembers == [ ];
          message = ''
            clan-destiny.ci.buildbot-master: these members of
            ${lib.concatStringsSep " and " roleGroups} have no account on this
            host: ${lib.concatStringsSep ", " absentMembers}. The authentication
            stack refuses a login with no account, and says nothing about why.
            Create the account here, or remove the login from the group.
          '';
        }
        {
          assertion = cfg.listenAddresses != [ ];
          message = ''
            clan-destiny.ci.buildbot-master: no listen address, so the web
            interface would be served nowhere. Set
            `clan-destiny.ci.buildbot-master.listenAddresses` to this host's
            tailnet addresses.
          '';
        }
        {
          assertion = nginxCanRunPamHelper && nginxCanReadShadow;
          message = ''
            clan-destiny.ci.buildbot-master: nginx cannot authenticate against the
            local account database on this host, so every request to the web
            interface would be refused. nginx needs the `shadow` group and a
            relaxed `NoNewPrivileges`, `CapabilityBoundingSet` and
            `SystemCallFilter` so that the setgid helper can run, and an nginx
            built with the authentication module. The syncthing module already
            arranges all of it; enable it on this host, or arrange the same
            here.
          '';
        }
        {
          assertion = lib.elem cfg.worker.host ownership.machines;
          message = ''
            clan-destiny.ci.buildbot-master: the worker host ${cfg.worker.host} is
            not a machine of this clan, so no signing policy would ever name it
            and it would build nothing. Name the build host.
          '';
        }
        {
          assertion = cfgNixGrpcStore.client.enable || cfgNixGrpcStore.receiver.enable;
          message = ''
            clan-destiny.ci.buildbot-master: ${hostName} declares no
            nix-grpc-store generator, so the master has no path for the
            certificate authority that the copy step checks each receiver
            against. Enable `clan-destiny.nix-grpc-store.receiver` or
            `clan-destiny.nix-grpc-store.client` on this host.
          '';
        }
        {
          assertion = cfg.signer.host != cfg.worker.host && (endPointOf cfg.signer.host) != null;
          message = ''
            clan-destiny.ci.buildbot-master: the signer host ${cfg.signer.host}
            is the build host, or has no `endPoint` in the host key table. The
            sign step dials it with a strict host key check, and the keys it
            holds must not be on the host whose worker this master drives.
          '';
        }
        {
          assertion = workerMacAddresses != [ ];
          message = ''
            clan-destiny.ci.buildbot-master: the host key table records no
            `macAddresses` for the build host. The worker is woken by a magic
            packet addressed to its hardware address, so without one it can
            never be started and every build would wait for a worker that does
            not arrive. Add the address to that host's entry, or set
            `clan-destiny.ci.buildbot-master.worker.wakeOnLan.macAddress` here.
          '';
        }
        {
          assertion = lanInterfaces != [ ];
          message = ''
            clan-destiny.ci.buildbot-master: this host has no interface in the
            `lan` role, so the magic packet has no link to leave by. The packet
            is a link-layer broadcast and cannot be routed. Give this host a
            `lan` interface in `clan-destiny.typed-tags.interfacesByRole`, or
            name one in
            `clan-destiny.ci.buildbot-master.worker.wakeOnLan.interface`.
          '';
        }
        {
          assertion = hostsWithNoEndPoint == [ ];
          message = ''
            clan-destiny.ci.buildbot-master: these hosts have no `endPoint` in the
            host key table: ${lib.concatStringsSep ", " hostsWithNoEndPoint}.
            A deployment dials that name, and the strict host key check compares
            it against the generated `known_hosts`. A host without one cannot be
            deployed to and cannot receive a closure. Add an `endPoint` for each
            of them to the host key table in destiny-config.
          '';
        }
        {
          assertion = unverifiableTargets == [ ];
          message = ''
            clan-destiny.ci.buildbot-master: the name this master would dial for
            these machines is not among their own host key names:
            ${lib.concatStringsSep ", " unverifiableTargets}.
            Every deployment to them would fail the strict host key check with
            no indication of why. Add the dialled name to that machine's
            `hostNames` in the host key table, or point its `endPoint` at a name
            already there.
          '';
        }
      ];

      warnings = lib.optional (lib.length workerMacAddresses > 1) ''
        clan-destiny.ci.buildbot-master: the host key table records
        ${toString (lib.length workerMacAddresses)} hardware addresses for the
        build host, and the magic packet is addressed to the first one. A host
        with more than one interface wakes on the one whose address is used, so
        the choice is recorded here rather than left to the order of the list.
        Set `clan-destiny.ci.buildbot-master.worker.wakeOnLan.macAddress` to the
        address of the interface that is wired, or leave the one that is.
      '';

      # The owner of the database has the same name, which is the role and the
      # account that logs in with peer authentication.
      clan-destiny.postgresql.databases = [
        {
          name = databaseName;
          owner = databaseName;
        }
      ];

      users = with usergroups.users.${user}; {
        groups = {
          ${user}.gid = lib.mkForce gid;
          ${cfg.changeSourceGroup}.gid = lib.mkForce usergroups.groups.${cfg.changeSourceGroup}.gid;
        }
        // lib.genAttrs roleGroups roleGroupOf;
        users.${user} = {
          uid = lib.mkForce uid;
          group = user;
          home = "/var/lib/${user}";
          createHome = true;
          isSystemUser = true;
          shell = pkgs.bash;
        };
        # Lets nginx reach the web socket in the runtime directory. The secrets
        # of the master have mode 0400.
        users.nginx.extraGroups = [ user ];
      };

      clan.core.vars.generators = {
        # The toolbelt writes these files, so the generator has hidden
        # persisted prompts and no script.
        clan-destiny-buildbot-master = {
          files.pbTlsCertChain.secret = false;
          files.pbTlsKey = {
            owner = user;
            mode = "0400";
          };
          prompts.pbTlsCertChain = {
            persist = true;
            type = "multiline";
            description = "The master's worker-listener certificate chain (PEM).";
          };
          prompts.pbTlsKey = {
            persist = true;
            type = "multiline";
            description = "The master's worker-listener private key (PEM, PKCS#8 label).";
          };
        };
        ${generators.buildbotCommon} = cfgBuildbotWorker.caGenerator;
        ${generators.buildbotWorkerPassword cfg.worker.host} = cfgBuildbotWorker.mkPasswordGenerator user;
        # The password of the change source. The gitolite hook on this host
        # reads this file through `changeSourceGroup`, because one file cannot
        # have two owners.
        ${generators.buildbotChangeSource} =
          lib.recursiveUpdate (cfgBuildbotWorker.mkPasswordGenerator user)
            {
              files.password = {
                group = cfg.changeSourceGroup;
                mode = "0440";
              };
            };
        # The private half of the key that can activate a system. Only this
        # host declares it.
        ${generators.deployActivateKey} = mkKeyGenerator user;
      };

      # The worker connects to this port from the build host. Without this
      # rule, the worker never connects and every build waits.
      networking.firewall.interfaces = typed-tags.repeatForInterfaces {
        allowedTCPPorts = [ cfg.pbPort ];
      } [ interfacesByRole.${cfg.interfaceRole} ];

      services.buildbot-master = {
        enable = true;
        inherit (cfg) package;
        inherit masterCfg;
        inherit user;
        group = user;
        home = "/var/lib/${user}";
        inherit dbUrl;
        pythonPackages = _pythonPackages: [ cfg.configPackage ] ++ cfg.plugins;
        # We need openssh for clan-destiny's deploy
        # build which runs directly on the master:
        packages = [ pkgs.openssh ];
      };

      systemd.services.buildbot-master = {
        # The target, not the server unit: the setup unit creates the role and
        # the database after the server starts.
        after = [ "postgresql.target" ];
        requires = [ "postgresql.target" ];
        # A deployment does not restart the master. A restart fails every
        # running build, also the deployment of this host. Restart the master
        # by hand when it is idle.
        #
        # The `preStart` of the NixOS module runs `buildbot create-master`,
        # which applies the migrations.
        restartIfChanged = false;
        serviceConfig = {
          # The variable gives a store path, not a secret.
          Environment = [
            "CLAN_DESTINY_BUILDBOT_MASTER_SETTINGS=${settingsFile}"
          ];
          # Twisted does not create the directory of the socket. The mode of
          # the directory controls the access, because Twisted sets the mode
          # of the socket after the bind. systemd also removes an old lock
          # file between two starts.
          RuntimeDirectory = runtimeDir;
          RuntimeDirectoryMode = "0750";
        };
      };

      security.pam.services.${cfg.pamService}.text = pamStack;

      # An unprivileged nginx worker writes the lockout counter. It cannot
      # create the directory, and nginx runs with `ProtectSystem = "strict"`.
      # Without these two lines, `authfail` records nothing and reports no
      # error, so the lockout does not work.
      systemd.tmpfiles.rules = [
        "d ${faillockDir} 0700 ${config.services.nginx.user} ${config.services.nginx.group} -"
      ];
      systemd.services.nginx.serviceConfig.ReadWritePaths = [ faillockDir ];

      environment.systemPackages = [ operatorCommand ];

      clan-destiny.nginx.certbotDomains = [ cfg.domain ];

      services.nginx.appendHttpConfig = ''
        limit_req_zone $binary_remote_addr zone=buildbot_login:1m rate=${toString cfg.loginRate}r/m;
      '';

      services.nginx.virtualHosts.${cfg.domain} = {
        listen = listenOn cfg.listenAddresses;
        forceSSL = true;
        # The vault agent writes the certificates.
        sslCertificate = "${certDir}/chain.pem";
        sslCertificateKey = "${certDir}/key.pem";
        extraConfig = ''
          # Each location already replaces this header. Refuse a request that
          # carries it, in case of an error in this configuration.
          if ($http_${lib.toLower (lib.replaceStrings [ "-" ] [ "_" ] authHeader)}) {
            return 400;
          }

          # Behind the socket, the master does not know that the page uses
          # TLS, so it sets none of these attributes on the session cookie.
          # The frontend never reads the cookie. Every location inherits this.
          proxy_cookie_flags ${sessionCookie} secure httponly samesite=strict;
        '';
        locations = {
          # Only the index is authenticated. The frontend is a single page, and
          # the other requests use the session cookie. Each authenticated
          # request blocks an nginx worker during a PAM call.
          "= /" = {
            extraConfig = ''
              ${authenticate}
              ${proxyToSocketAuthenticated}
            '';
          };
          # The static files, the frontend configuration and the data API. The
          # data API uses the session cookie and the authorization rules
          # (`buildbot/www/rest.py:161`). The other files carry no build data.
          "/" = {
            extraConfig = proxyToSocket;
          };
          # The websocket checks the cookie but accepts any origin
          # (`buildbot/www/ws.py:193-210`). A page of another site could open
          # it with the cookie of a user. A browser always sends `Origin`, so
          # refuse a missing or foreign one.
          "= /ws" = {
            proxyWebsockets = true;
            extraConfig = ''
              if ($http_origin != "${origin}") {
                return 403;
              }
              ${proxyToSocket}
              ${streamTimeouts}
            '';
          };
          # The login button and an expired session send the browser to
          # `/auth/login?redirect=<page>`, but we use
          # `buildbot.www.auth.RemoteUserAuth` which unconditionally answers
          # 403 for this path and requires logins to go through the index. The
          # redirect query string argument is forwarded as a fragment that the
          # web ui (react-router's `HashRouter`) will honor.
          "= /auth/login".return = "302 /#$arg_redirect";
          # The frontend does not use the event stream, and `EventResource`
          # has no authorization (`buildbot/www/sse.py:64-160`).
          "/sse".return = "404";
          # The changes come through the worker listener, not a web hook.
          "/change_hook".extraConfig = "deny all;";
        };
      };
    })
  ];
}
