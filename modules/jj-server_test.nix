{ pkgs, ... }:
let
  trustDomain = "example.com";
  issuer = "https://spire.${trustDomain}";
  jj-server = pkgs.callPackage ../packages/jj-server { };

  spireAgent =
    { config, ... }:
    {
      environment.variables.SPIFFE_ENDPOINT_SOCKET =
        config.services.spire.agent.settings.agent.socket_path;

      # Written into each machine's state_dir by the test script before it boots
      virtualisation.credentials = {
        "spire.trust_bundle".source = "./trust_bundle";
        "spire.join_token".source = "./join_token";
      };
      systemd.services.spire-agent.serviceConfig.ImportCredential = [
        "spire.trust_bundle"
        "spire.join_token"
      ];

      services.spire.agent = {
        enable = true;
        settings = {
          agent = {
            trust_domain = trustDomain;
            server_address = "spire";
            trust_bundle_path = "$CREDENTIALS_DIRECTORY/spire.trust_bundle";
            trust_bundle_format = "pem";
            join_token_file = "$CREDENTIALS_DIRECTORY/spire.join_token";
          };
          plugins = {
            KeyManager.memory.plugin_data = { };
            NodeAttestor.join_token.plugin_data = { };
            WorkloadAttestor.systemd.plugin_data = { };
            WorkloadAttestor.unix.plugin_data = { };
          };
        };
      };
    };
in
{
  name = "jj-server";

  globalTimeout = 300;

  nodes.spire = {
    services.spire.server = {
      enable = true;
      openFirewall = true;
      settings = {
        server = {
          trust_domain = trustDomain;
          jwt_issuer = issuer;
        };
        plugins = {
          KeyManager.memory.plugin_data = { };
          DataStore.sql.plugin_data = {
            database_type = "sqlite3";
            connection_string = "$STATE_DIRECTORY/datastore.sqlite3";
          };
          NodeAttestor.join_token.plugin_data = { };
        };
      };
    };
  };

  nodes.server = {
    imports = [
      spireAgent
      ./jj-server.nix
    ];
    # Both need the agent, which attests only once the test script has
    # written its join token.
    environment.systemPackages = [ pkgs.curl ];
    systemd.services.jj-server.wantedBy = pkgs.lib.mkForce [ ];
    systemd.services.spire-oidc-discovery-provider.wantedBy = pkgs.lib.mkForce [ ];
    services.jj-server = {
      enable = true;
      package = jj-server;
      settings.HOST = "::";
      openFirewall = true;
      spiffe = {
        enable = true;
        inherit issuer;
      };
    };
  };

  nodes.client =
    { config, home-manager, ... }:
    {
      imports = [
        spireAgent
        ./spire/svid.nix
        home-manager.nixosModules.home-manager
      ];
      environment.systemPackages = [ jj-server ];

      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
      };

      spire.svids.jj-server = {
        user = "alice";
        jwt.jj-server = { };
      };

      home-manager.useGlobalPkgs = true;
      home-manager.users.alice = {
        imports = [ ./home/jj/jj-server.nix ];
        home.stateVersion = "26.05";
        programs.bash.enable = true;
        programs.jujutsu.settings.user = {
          name = "Alice";
          email = "alice@example.com";
        };
        programs.jj-server = {
          enable = true;
          package = jj-server;
          authTokenFile = config.spire.svids.jj-server.paths."jwt-jj-server";
        };
      };
    };

  testScript =
    { nodes, ... }:
    let
      adminSocket = nodes.spire.services.spire.server.settings.server.socket_path;
    in
    ''
      import json
      import shlex

      def provision(machine, spiffe_id):
          bundle = spire.succeed("spire-server bundle show -socketPath ${adminSocket}")
          (machine.state_dir / "trust_bundle").write_text(bundle)
          token = spire.succeed(
              f"spire-server token generate -socketPath ${adminSocket} -spiffeID {spiffe_id}"
          ).split()[1]
          (machine.state_dir / "join_token").write_text(token)

      def entry(parent, spiffe_id, selector):
          spire.succeed(
              f"spire-server entry create -socketPath ${adminSocket} "
              f"-parentID spiffe://${trustDomain}/{parent} -spiffeID spiffe://${trustDomain}/{spiffe_id} "
              f"-selector {selector}"
          )

      def alice(command):
          return f"runuser --user alice -- bash --login -c {shlex.quote(command)}"

      def as_alice(command):
          status, out = client.execute(alice(f"({command}) 2>/tmp/alice.err"))
          t.assertEqual(status, 0, client.succeed("cat /tmp/alice.err"))
          return out


      spire.wait_for_unit("spire-server.service", timeout=60)
      spire.wait_until_succeeds("spire-server healthcheck -socketPath ${adminSocket}", timeout=30)

      entry("node/server", "service/jj-server-oidc", "systemd:id:spire-oidc-discovery-provider.service")
      entry("node/client", "user/alice", "unix:uid:1000")

      provision(server, "spiffe://${trustDomain}/node/server")
      provision(client, "spiffe://${trustDomain}/node/client")

      with subtest("jj-server gets the signing keys from the local agent"):
          server.wait_for_unit("spire-agent.service", timeout=60)
          server.systemctl("start spire-oidc-discovery-provider.service jj-server.service")
          server.wait_until_succeeds(
              "curl --fail --silent http://127.0.0.1:8091/keys | grep -q '\"kid\"'", timeout=60
          )
          server.wait_for_unit("jj-server.service", timeout=30)
          server.wait_for_open_port(8080, timeout=30)

      with subtest("spire.svids keeps alice's JWT-SVID"):
          client.wait_for_unit("spire-agent.service", timeout=60)
          client.wait_for_unit("jj-server-svid.service", timeout=60)
          t.assertEqual(client.succeed("stat -c %U /run/jj-server-svid/jwt-jj-server.token").strip(), "alice")
          t.assertIn(
              "JJ_SERVER_CLIENT_AUTH_TOKEN_FILE=/run/jj-server-svid/jwt-jj-server.token",
              as_alice("env"),
          )

      with subtest("requests without a valid JWT-SVID are refused"):
          client.fail("JJ_SERVER_USE_DAEMON=0 jj server init --server http://server:8080 --create --repo-id nope /tmp/nope")
          wrong = json.loads(as_alice(
              "spire-agent api fetch jwt -audience not-jj-server -output json -socketPath /run/spire/agent/public/api.sock"
          ))
          wrong_token = wrong[0]["svids"][0]["svid"]
          client.fail(alice(
              f"env -u JJ_SERVER_CLIENT_AUTH_TOKEN_FILE JJ_SERVER_CLIENT_AUTH_TOKEN={wrong_token} JJ_SERVER_USE_DAEMON=0 "
              "jj server init --server http://server:8080 --create --repo-id nope2 /tmp/nope2"
          ))
          server.fail("journalctl -u jj-server.service | grep -F 'repo: nope'")

      with subtest("a workspace written through the daemon"):
          as_alice(
              "jj server init --server http://server:8080 --create --repo-id hello ~/ws1 && "
              "cd ~/ws1 && echo hi > README && jj describe -m 'add greeting' && jj new"
          )
          print(as_alice("cd ~/ws1 && jj server daemon status 2>&1"))

      with subtest("a second workspace sees it straight from the server"):
          as_alice("JJ_SERVER_USE_DAEMON=0 jj server clone --server http://server:8080 hello ~/ws2")
          t.assertEqual(
              as_alice(
                  "cd ~/ws2 && JJ_SERVER_USE_DAEMON=0 jj file show -r 'description(substring:\"add greeting\")' README"
              ).strip(),
              "hi",
          )
    '';
}
