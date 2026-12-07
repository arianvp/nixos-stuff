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
    settings.hooks = {
      # Replace bashEditDiff. When @ became a different change or got new parents,
      # the command moved the working copy rather than editing files: show nothing.
      PreToolUse = map (h: h // { matcher = "Bash"; }) (
        hook "claude-bash-diff-pre" ''
          input="$(cat)"
          state="''${TMPDIR:-/tmp}/claude-bash-diff/$(jq -r .tool_use_id <<<"$input")"
          root="$(jj workspace root 2>/dev/null)" || exit 0
          jj -R "$root" --quiet util snapshot
          mkdir -p "$(dirname "$state")"
          printf '%s\n%s\n' "$root" "$(jj -R "$root" --ignore-working-copy op log -n1 --no-graph -T id)" >"$state"
        ''
      );
      PostToolUse = map (h: h // { matcher = "Bash"; }) (
        hook "claude-bash-diff-post" ''
          input="$(cat)"
          state="''${TMPDIR:-/tmp}/claude-bash-diff/$(jq -r .tool_use_id <<<"$input")"
          [ -f "$state" ] || exit 0
          { read -r root; read -r op; } <"$state"
          rm "$state"
          jj -R "$root" --quiet util snapshot
          j() { jj -R "$root" --ignore-working-copy --no-pager --color=never "$@"; }
          shape() { j log --no-graph -r "$1" -T 'change_id ++ parents.map(|c| c.commit_id()).join(",")'; }
          before="at_operation($op, @)"
          [ "$(shape "$before")" = "$(shape @)" ] || exit 0
          diff="$(j diff --git --from "$before" --to @)"
          [ -n "$diff" ] || exit 0
          lines="$(wc -l <<<"$diff")"
          if [ "$lines" -gt 400 ]; then
            diff="$(j diff --stat --from "$before" --to @)"$'\n'"(diff of $lines lines elided)"
          fi
          jq -n --arg msg "$diff" '{systemMessage: $msg}'
        ''
      );
    };
    # bashEditDiff only recognises git commands as moving the working copy, so
    # `jj edit` and `jj new` dump the whole change. The Bash hooks above replace it.
    settings.bashEditDiffEnabled = false;
  };
}
