{
  config,
  lib,
  pkgs,
  ...
}:
let
  hook = import ./hook.nix { inherit config lib pkgs; };
in
{
  programs.claude-code = {
    rules.jj-rebase-mine = ''
      `jj rebase-mine` rebases all of the user's local mutable stacks onto `trunk()`.
      After running `jj git fetch`, `jj fetch`, `jj fetchm` or `jj stack merge`, offer to
      run it. `jj stack merge` only rebases the stack it merged; other stacks still need it.
      Don't run it unprompted; it rewrites every local stack.
    '';
    settings.hooks = {
      # Only refreshes remote bookmarks so trunk() is current; never moves @.
      # stdout of SessionStart hooks is injected into the context, so only the
      # rebase hint goes there.
      SessionStart = map (h: h // { matcher = "startup|resume"; }) (
        hook "claude-session-fetch" ''
          trunk() { jj --ignore-working-copy log --no-graph -r 'trunk()' -T commit_id; }
          before="$(trunk 2>/dev/null)" || exit 0
          timeout 30 jj git fetch >&2 || true
          if [ "$(trunk)" != "$before" ] &&
            [ -n "$(jj --ignore-working-copy log --no-graph -r 'mutable() & mine() ~ trunk()::' -T 'change_id ++ "\n"')" ]; then
            echo "Fetching at session start moved trunk() and some of the user's local changes are no longer based on it. Suggest running \`jj rebase-mine\`."
          fi
        ''
      );
    };
  };
}
