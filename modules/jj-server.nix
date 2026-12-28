{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.jj-server;

  toEnv = v: if lib.isBool v then lib.boolToString v else toString v;
in
{
  options.services.jj-server = {
    enable = lib.mkEnableOption "jj-server, a shared commit storage service for jj";

    package = lib.mkPackageOption pkgs "jj-server" { };

    settings = lib.mkOption {
      description = ''
        Environment variables for jj-server. Every flag in `jj-server --help`
        reads the variable of the same upper-case name. Put secrets in
        {option}`environmentFile` instead.
      '';
      default = { };
      type = lib.types.submodule {
        freeformType = lib.types.attrsOf (
          lib.types.oneOf [
            lib.types.str
            lib.types.int
            lib.types.bool
          ]
        );
        options = {
          HOST = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = ''
              Address to listen on for gRPC. A non-loopback address requires
              authentication, or `JJ_SERVER_ALLOW_UNAUTHENTICATED`.
            '';
          };
          PORT = lib.mkOption {
            type = lib.types.port;
            default = 8080;
            description = "Port to listen on for gRPC.";
          };
          STORE_TYPE = lib.mkOption {
            type = lib.types.enum [
              "memory"
              "sqlite"
              "postgres"
              "spanner"
            ];
            default = "sqlite";
            description = "Where to keep metadata: commits, trees, operations and workspaces.";
          };
          SQLITE_PATH = lib.mkOption {
            type = lib.types.str;
            default = "/var/lib/jj-server/jj_server.db";
            description = ''
              SQLite database for `STORE_TYPE = "sqlite"`. File contents go
              next to it in `<path>.blobs` unless `BLOB_PATH` is set.
            '';
          };
          SPILL_DIR = lib.mkOption {
            type = lib.types.str;
            default = "/var/cache/jj-server";
            description = "Directory for streams that exceed the in-memory budget.";
          };
        };
      };
    };

    spiffe = {
      enable = lib.mkEnableOption ''
        authentication with JWT-SVIDs. The SPIRE OIDC Discovery Provider serves
        the trust domain's JWT signing keys to jj-server on loopback, from the
        local SPIRE agent, which needs a registration entry for
        `systemd:id:spire-oidc-discovery-provider.service`.

        jj-server does not authorize by subject: any workload in the trust
        domain can get a JWT-SVID for {option}`audience` and use it
      '';

      issuer = lib.mkOption {
        type = lib.types.str;
        example = "https://spire.example.com";
        description = ''
          The `jwt_issuer` of the SPIRE server, which it puts in the `iss`
          claim. It only has to match; nothing fetches it.
        '';
      };

      audience = lib.mkOption {
        type = lib.types.str;
        default = "jj-server";
        description = "Audience that clients request their JWT-SVIDs for.";
      };

      jwksPort = lib.mkOption {
        type = lib.types.port;
        default = 8091;
        description = "Loopback port the OIDC Discovery Provider serves the keys on.";
      };
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Environment file for secret settings, such as `POSTGRES_URL` or the S3
        credentials.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open {option}`settings.PORT` in the firewall.";
    };
  };

  imports = [ ./spire/oidc-discovery-provider.nix ];

  config = lib.mkIf cfg.enable {
    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.settings.PORT ];

    services.jj-server.settings = lib.mkIf cfg.spiffe.enable {
      JJ_SERVER_AUTH_OIDC_ISSUER = cfg.spiffe.issuer;
      JJ_SERVER_AUTH_OIDC_AUDIENCE = cfg.spiffe.audience;
      JJ_SERVER_AUTH_OIDC_JWKS_URI = "http://127.0.0.1:${toString cfg.spiffe.jwksPort}/keys";
    };

    spire.oidc-discovery-provider = lib.mkIf cfg.spiffe.enable {
      enable = true;
      settings = {
        domains = [ "127.0.0.1" ];
        allow_insecure_scheme = true;
        insecure_addr = "127.0.0.1:${toString cfg.spiffe.jwksPort}";
      };
    };

    systemd.services.spire-oidc-discovery-provider = lib.mkIf cfg.spiffe.enable {
      wants = [ "spire-agent.service" ];
      after = [ "spire-agent.service" ];
    };

    systemd.services.jj-server = {
      description = "jj-server";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "network-online.target"
      ]
      ++ lib.optional cfg.spiffe.enable "spire-oidc-discovery-provider.service";
      after = [
        "network-online.target"
      ]
      ++ lib.optional cfg.spiffe.enable "spire-oidc-discovery-provider.service";

      environment = lib.mapAttrs (_: toEnv) cfg.settings;

      serviceConfig = {
        ExecStart = lib.getExe cfg.package;
        Restart = "on-failure";
        DynamicUser = true;
        StateDirectory = "jj-server";
        StateDirectoryMode = "0700";
        CacheDirectory = "jj-server";
        CacheDirectoryMode = "0700";
        EnvironmentFile = lib.mkIf (cfg.environmentFile != null) [ cfg.environmentFile ];

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "~@resources"
        ];
        UMask = "0077";
      };
    };
  };
}
