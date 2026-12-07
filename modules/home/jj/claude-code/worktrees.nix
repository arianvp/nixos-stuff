{
  config,
  lib,
  pkgs,
  ...
}:
let
  hook = import ./hook.nix { inherit config lib pkgs; };
  # Not under .claude/: Claude's sandbox mounts the project's .claude/ read-only,
  # which would make every worktree beneath it read-only too.
  worktrees = ".work";
in
{
  programs.git.ignores = [ "${worktrees}/" ];

  # Don't add worktrees to watchman's ignore_dirs: they have no .git, so watch-project
  # from inside one resolves to the parent repo's watch, which would then hide them.
  programs.claude-code = {
    rules.jj-worktrees = ''
      Worktrees are jj workspaces created by a WorktreeCreate hook. ExitWorktree cannot
      verify their state and always refuses `action: "remove"`, so pass `discard_changes: true`.
      This is safe: `jj workspace remove` snapshots the working copy before deleting it.
    '';
    # Claude's worktree hooks are shaped after git, which identifies worktrees by
    # path: WorktreeCreate gets a name and must return a path, WorktreeRemove gets
    # only that path. jj identifies workspaces by name instead: `workspace add`
    # takes a path and names the workspace after its basename, `workspace remove`
    # takes only names. So remove recovers the name from the path's basename.
    settings.hooks = {
      WorktreeCreate = hook "claude-worktree-create" ''
        # Anchor at the main checkout so worktrees created from a worktree don't nest.
        # In a secondary workspace .jj/repo is a file pointing at the main .jj/repo.
        # `jj workspace root --name default` fails if that workspace has no recorded path.
        root="$(jj workspace root)"
        if [ -f "$root/.jj/repo" ]; then
          root="$(cd "$root/.jj" && realpath "$(cat repo)/../..")"
        fi
        name="$(jq -r .name)"
        dest="$root/${worktrees}/$name"
        # Remote Control recreates the worktree of each session it resumes after a
        # restart; hand back the workspace that is still there.
        if [ -d "$dest" ] && [ "$(jj -R "$root" workspace root --name "$name" 2>/dev/null)" = "$dest" ]; then
          echo "$dest"
          exit 0
        fi
        mkdir -p "$dest"
        # Commands run from another workspace leave the main checkout stale when they
        # rewrite its @, and every jj command below would then refuse to run.
        jj -R "$root" workspace update-stale >&2
        # Best effort: when offline, fall back to the last fetched trunk.
        timeout 30 jj -R "$root" git fetch >&2 || true
        # Claude counts a worktree's commits from the main checkout's git HEAD and
        # keeps worktrees with commits when the session ends. Move the main checkout
        # to trunk() so a fresh worktree doesn't start out "ahead", but only when it
        # is idle: no edits, no description, and not on top of the user's own changes.
        q() { jj -R "$root" log --no-graph -r "$1" -T change_id; }
        if [ -n "$(q '@ ~ trunk()+')" ]; then
          if [ -n "$(q '@ & empty() & description(exact:"") & children(::trunk())')" ]; then
            jj -R "$root" new 'trunk()' >&2
          else
            echo "Main checkout is not on trunk() and not idle; left it alone. This worktree will likely be kept when the session ends." >&2
          fi
        fi
        jj -R "$root" workspace add -r 'trunk()' "$dest" >&2
        echo "$dest"
      '';
      WorktreeRemove = hook "claude-worktree-remove" ''
        path="$(jq -r .worktree_path)"
        # WorktreeCreate puts worktrees at <main checkout>/${worktrees}/<name>.
        jj -R "$(dirname "$(dirname "$path")")" workspace remove "$(basename "$path")" >&2
      '';
    };
  };
}
