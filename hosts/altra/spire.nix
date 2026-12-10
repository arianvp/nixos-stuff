{
  config,
  lib,
  pkgs,
  ...
}:
let
  # altra has no working public route, so agents reach the server over
  # Tailscale, which also serves the bundle endpoint with a WebPKI certificate.
  tailscaleName = "altra-47d5-2c15.bunny-minnow.ts.net";
  bundlePort = 8443;
  bundleLocalPort = 8444;
  tailscale = lib.getExe config.services.tailscale.package;
in
{
  imports = [
    ../../modules/spire/controller-manager.nix
  ];

  services.spire.agent = {
    enable = true;
    settings = {
      agent = {
        trust_bundle_url = "https://${tailscaleName}:${toString bundlePort}";
        trust_bundle_format = "spiffe";
        server_address = tailscaleName;
        rebootstrap_mode = "auto";
        rebootstrap_delay = "2m";
        trust_domain = "nixos.sh";
        log_level = "debug";
      };
      plugins.KeyManager.disk.plugin_data.directory = "$STATE_DIRECTORY";
      plugins.WorkloadAttestor.unix.plugin_data = { };
      plugins.WorkloadAttestor.systemd.plugin_data = { };
      plugins.NodeAttestor.tpm = {
        plugin_cmd = lib.getExe' pkgs.spire-tpm-plugin "tpm_attestor_agent";
        plugin_data = { };
      };
    };
  };

  environment.variables.SPIFFE_ENDPOINT_SOCKET =
    config.services.spire.agent.settings.agent.socket_path;
  systemd.globalEnvironment.SPIFFE_ENDPOINT_SOCKET =
    config.services.spire.agent.settings.agent.socket_path;

  environment.systemPackages = [ pkgs.spire-tpm-plugin ];

  services.spire.controllerManager.enable = true;
  services.spire.controllerManager.staticEntries = {
    altra.spec = {
      parentID = "spiffe://nixos.sh/spire/server";
      spiffeID = "spiffe://nixos.sh/server/altra";
      selectors = [
        "tpm:manufacturer:id:4E544300"
        "tpm:model:NPCT75x"
        "tpm:version:id:00070002"
        "tpm:pub_hash:856dd0443668292a66fabd29f778345f7c1a82bbc9b55d99ceb462cdba0897f6"
      ];
    };
    arian.spec = {
      parentID = "spiffe://nixos.sh/server/altra";
      spiffeID = "spiffe://nixos.sh/user/arian";
      selectors = [ "unix:uid:1000" ];
    };
  };

  # tailscaled terminates TLS with the node's own certificate and renews it.
  systemd.services.spire-bundle-tailscale-serve = {
    description = "Serve the SPIRE bundle endpoint over Tailscale";
    wantedBy = [ "multi-user.target" ];
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStartPre = "${tailscale} wait";
      ExecStart = "${tailscale} serve --bg --https=${toString bundlePort} https+insecure://[::1]:${toString bundleLocalPort}";
      ExecStop = "${tailscale} serve --https=${toString bundlePort} off";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
    config.services.spire.server.settings.server.bind_port
  ];

  services.spire.server = {
    enable = true;
    settings = {
      server = {
        trust_domain = "nixos.sh";
        log_level = "debug";
        federation = {
          bundle_endpoint = {
            address = "::1";
            port = bundleLocalPort;
            profile.https_spiffe = { };
          };
        };
      };
      plugins = {
        KeyManager.disk.plugin_data.keys_path = "$STATE_DIRECTORY/keys.json";
        DataStore.sql.plugin_data = {
          database_type = "sqlite3";
          connection_string = "$STATE_DIRECTORY/datastore.sqlite3";
        };
        NodeAttestor.http_challenge.plugin_data = {
          required_port = 80;
          allowed_dns_patterns = [ ".*\\.nixos.sh" ];
        };
        NodeAttestor.join_token.plugin_data = { };
        NodeAttestor.tpm = {
          plugin_cmd = lib.getExe' pkgs.spire-tpm-plugin "tpm_attestor_server";
          plugin_data = {
            ca_path = "${../../modules/spire/certs}"; # TODO: types.path
          };
        };

      };
    };
  };
}
