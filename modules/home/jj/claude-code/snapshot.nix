{
  config,
  lib,
  pkgs,
  ...
}:
let
  hook = import ./hook.nix { inherit config lib pkgs; };
  # Claude Code waits on these hooks, so they get a timeout.
  snapshot = map (h: h // { hooks = map (c: c // { timeout = 30; }) h.hooks; }) (
    hook "claude-jj-snapshot" ''
      cd "$(jq -r .cwd)" 2>/dev/null || exit 0
      jj root >/dev/null 2>&1 || exit 0
      # stdout of UserPromptSubmit hooks is injected into the context.
      jj util snapshot >/dev/null
    ''
  );
in
{
  programs.claude-code.settings.hooks = {
    UserPromptSubmit = snapshot;
    Stop = snapshot;
    StopFailure = snapshot;
    SubagentStop = snapshot;
  };
}
