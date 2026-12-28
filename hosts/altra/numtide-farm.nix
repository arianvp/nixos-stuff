# aarch64-linux builder for Numtide's farm
{ nix-grpc-store }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  farm = "farm.numtide.com";
  niks3Url = "https://niks3.numtide.com";
  spiffe = path: "spiffe://numtide.com/nix-farm/${path}";

  user = "nix-grpc-daemon";
  socket = "/run/spire/numtide/public/api.sock";
  svid = config.spire.svids.numtide-farm;
  tokenFile = "/run/numtide-farm-token/token";

  spire = config.services.spire.agent.package;

  agentConfig = (pkgs.formats.hcl1 { }).generate "numtide-spire-agent.conf" {
    agent = {
      trust_domain = "numtide.com";
      data_dir = "$STATE_DIRECTORY";
      server_address = "spire.numtide.com";
      server_port = 8081;
      trust_bundle_url = "https://spire.numtide.com:8443";
      trust_bundle_format = "spiffe";
      socket_path = socket;
    };
    plugins = {
      NodeAttestor.tpm = {
        plugin_cmd = lib.getExe' pkgs.spire-tpm-plugin "tpm_attestor_agent";
        plugin_data = { };
      };
      KeyManager.disk.plugin_data.directory = "$STATE_DIRECTORY";
      WorkloadAttestor.unix.plugin_data = { };
    };
  };
in
{
  imports = [
    nix-grpc-store.nixosModules.server
    ../../modules/spire/svid.nix
  ];

  # ./spire.nix runs the agent for nixos.sh; an agent has one trust domain
  systemd.services.numtide-spire-agent = {
    description = "SPIRE agent of numtide.com";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      ExecStart = "${lib.getExe' spire "spire-agent"} run -expandEnv -config ${agentConfig}";
      Restart = "always";
      RestartSec = "10s";
      User = "spire-agent";
      Group = "spire-agent";
      SupplementaryGroups = [ config.security.tpm2.tssGroup ];
      StateDirectory = "spire/numtide";
      StateDirectoryMode = "0700";
      RuntimeDirectory = "spire/numtide/public";
      UMask = "0027";
    };
  };

  spire.svids.numtide-farm = {
    socketPath = socket;
    group = user;
  };
  systemd.services.numtide-farm-svid = {
    wants = [ "numtide-spire-agent.service" ];
    after = [ "numtide-spire-agent.service" ];
    # the SPIRE entry selects this user
    serviceConfig.User = user;
  };

  systemd.services.numtide-farm-token = {
    description = "Token for Numtide's binary cache";
    wantedBy = [ "multi-user.target" ];
    wants = [ "numtide-spire-agent.service" ];
    after = [ "numtide-spire-agent.service" ];
    startLimitIntervalSec = 0;
    path = [
      spire
      pkgs.gawk
    ];
    script = ''
      while true; do
        if spire-agent api fetch jwt -audience ${niks3Url} -socketPath ${socket} \
          | awk '/^token\(/ { getline; gsub(/[ \t]/, ""); print; exit }' >token.new && [ -s token.new ]; then
          mv token.new token
          ${lib.getExe' config.systemd.package "systemd-notify"} --ready
          sleep 120
        else
          sleep 10
        fi
      done
    '';
    serviceConfig = {
      Type = "notify";
      NotifyAccess = "all";
      Restart = "always";
      RestartSec = "5s";
      User = user;
      Group = user;
      UMask = "0077";
      RuntimeDirectory = baseNameOf (dirOf tokenFile);
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = true;
      WorkingDirectory = dirOf tokenFile;
    };
  };

  services.nix-grpc-daemon = {
    enable = true;
    workerName = "altra";
    roles = [ "builder" ];
    listen = "[::1]:50052";
    scheduler = "${farm}:50051";
    tunnel = {
      balancers = [ "${farm}:50053" ];
      count = 2;
    };
    maxJobs = 8;
    minFree = "100G";
    tls = {
      certFile = svid.paths.cert;
      keyFile = svid.paths.key;
      clientCaFile = svid.paths.bundle;
    };
    trustedProxies = [ (spiffe "lb/*") ];
    accessRules =
      map
        (path: {
          cn = spiffe path;
          role = "trusted";
        })
        [
          "client/*"
          "worker/*"
          "lb/*"
        ];
    oidc.providers = {
      numtide = {
        issuer = "https://id.numtide.com";
        audience = "grpc://${farm}:50051";
        rules = [
          {
            bound_subject = [ (spiffe "client/*") ];
            scopes = [ "admin" ];
          }
        ];
      };
      nixos-sh = {
        issuer = "https://id.nixos.sh";
        audience = "grpc://${farm}:50051";
        rules = [
          {
            bound_subject = [ "spiffe://nixos.sh/user/arian" ];
            scopes = [ "write" ];
          }
        ];
      };
      nixbot = {
        issuer = "https://nixbot.numtide.com";
        audience = "nix-farm";
        rules = [
          {
            bound_claims.effect = [ "build" ];
            scopes = [ "write" ];
          }
        ];
      };
      keycloak = {
        issuer = "https://auth.numtide.com/realms/numtide-internal";
        audience = "nix-farm";
        rules = [
          {
            bound_claims.groups = [ "numtiders" ];
            scopes = [ "write" ];
          }
        ];
      };
    };
    niks3 = {
      package = nix-grpc-store.inputs.niks3.packages.${pkgs.stdenv.hostPlatform.system}.default;
      url = niks3Url;
      cacheUrl = "https://cache.numtide.com";
      inherit tokenFile;
      publicKeys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
    };
  };
  systemd.services.nix-grpc-daemon = {
    wants = [
      svid.unit
      "numtide-farm-token.service"
    ];
    after = [
      svid.unit
      "numtide-farm-token.service"
    ];
  };
}
