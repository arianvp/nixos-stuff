rex:
{ config, lib, ... }:
{
  imports = [ rex.nixosModules.default ];

  home-manager.users.arian.programs.claude-code.rex.executable =
    lib.getExe config.services.rex.package;

  services.rex.loginServer = {
    enable = true;
    # Any user device on the tailnet may act as arian; tagged devices may not.
    accounts.arian.principals = [ "tailscale:*" ];
    tailscaleServe.enable = true;
  };
}
