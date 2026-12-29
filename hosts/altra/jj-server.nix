{ config, ... }:
{
  imports = [ ../../modules/jj-server.nix ];

  services.jj-server = {
    enable = true;
    settings = {
      HOST = "::";
      # Anyone on the tailnet can read and write
      JJ_SERVER_ALLOW_UNAUTHENTICATED = true;
    };
  };

  networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
    config.services.jj-server.settings.PORT
  ];

  home-manager.users.arian.programs.jj-server.enable = true;
}
