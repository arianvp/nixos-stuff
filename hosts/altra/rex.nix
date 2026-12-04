rex:
{ config, lib, ... }:
{
  imports = [ rex.nixosModules.default ];

  # Records `claude --resume <id>` for the pane so the server restarts the
  # session after a reboot.
  home-manager.users.arian.programs.claude-code.settings.hooks.SessionStart = [
    {
      hooks = [
        {
          type = "command";
          command = "${lib.getExe config.services.rex.package} __internal session-start --agent claude --feature-session-naming=false";
          timeout = 5;
        }
      ];
    }
  ];

  services.rex.loginServer = {
    enable = true;
    # Any user device on the tailnet may act as arian; tagged devices may not.
    accounts.arian.principals = [ "tailscale:*" ];
    tailscaleServe.enable = true;
  };
}
