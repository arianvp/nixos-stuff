{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.claude-code.rex;
in
{
  options.programs.claude-code.rex.executable = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    # Rex.app is installed by hand on macOS; its bundled CLI matches the
    # server the app runs.
    default =
      if pkgs.stdenv.hostPlatform.isDarwin then
        "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
      else
        null;
    description = "The rex CLI that the SessionStart hook runs, or null for no hook.";
  };

  # Records `claude --resume <id>` for the pane so Rex restarts the session
  # after a reboot.
  config.programs.claude-code.settings.hooks.SessionStart = lib.mkIf (cfg.executable != null) [
    {
      hooks = [
        {
          type = "command";
          command = "${lib.escapeShellArg cfg.executable} __internal session-start --agent claude --feature-session-naming=false";
          timeout = 5;
        }
      ];
    }
  ];
}
