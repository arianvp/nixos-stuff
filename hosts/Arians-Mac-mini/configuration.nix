{ config, ... }:
let
  spireServer = "altra-47d5-2c15.bunny-minnow.ts.net";
in
{
  imports = [
    ../../modules/nix/m4.nix
    ../../modules/spire/agent-darwin.nix
  ];

  # Attests once with a join token, made on altra with
  #   spire-server token generate -spiffeID spiffe://nixos.sh/server/arians-mac-mini
  # and placed in join_token_file, owned by spire-agent.
  services.spire.agent = {
    enable = true;
    settings = {
      agent = {
        trust_domain = "nixos.sh";
        server_address = spireServer;
        trust_bundle_url = "https://${spireServer}:8443";
        trust_bundle_format = "spiffe";
        join_token_file = "/etc/credstore/spire-agent-join-token";
      };
      plugins = {
        KeyManager.disk.plugin_data.directory = config.services.spire.agent.settings.agent.data_dir;
        NodeAttestor.join_token.plugin_data = { };
        WorkloadAttestor.unix.plugin_data = { };
      };
    };
  };

  environment.variables.SPIFFE_ENDPOINT_SOCKET =
    config.services.spire.agent.settings.agent.socket_path;

  # Headless: the display may sleep, the machine must not, or Rex and
  # Tailscale drop off the network.
  power.sleep.computer = "never";
  power.sleep.harddisk = "never";
  power.restartAfterPowerFailure = true;
  power.restartAfterFreeze = true;
  networking.wakeOnLan.enable = true;

  # Fallback for reaching Rex when the GUI session is gone: `rex -S ssh://...`
  # starts the server over ssh.
  services.openssh.enable = true;

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 6;
}
