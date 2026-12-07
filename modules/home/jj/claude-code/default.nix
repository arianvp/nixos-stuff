{
  imports = [
    ./bash-diff.nix
    ./session-fetch.nix
    ./snapshot.nix
    ./worktrees.nix
  ];

  programs.claude-code = {
    rules.jj-submit = ''
      Submit changes for review with `jj stack submit [<head>]` rather than pushing
      bookmarks and opening pull requests by hand. It creates one PR per change in the
      stack and keeps them up to date on later submits. Preview with `--dry-run` first.
      Never submit a merge change made only for testing; submit each of its parents instead.
      Before working on a change that has a PR, and after a PR was merged outside
      `jj stack merge` (e.g. in the GitHub UI), run `jj stack sync <head>`.
      `jj stack merge` already syncs itself when it waits for the merge.
    '';
    rules.jj-stacking = ''
      When creating a new change, only stack it on top of another change if it logically
      depends on it. Otherwise base it on trunk (`jj new 'trunk()'`) so each change can
      be reviewed and landed independently.
      Changes that only get CI passing when combined do depend on each other: stack
      them, since none of their PRs could go green on its own.
      To test several independent changes together, create a merge change on top of
      them with `jj new <c1> <c2> <c3>` instead of stacking them on each other.
    '';
    settings.sandbox.filesystem = {
      allowRead = [
        "~/.config/jj/"
        "~/.config/git/"
        # WARNING: this exposes the GitHub token to the sandbox if it lives on disk.
        #
        # git's credential helper for github.com is `gh auth git-credential`,
        # which needs to read this directory. config.yml is managed by
        # home-manager (programs.gh) and harmless, but hosts.yml is written by
        # `gh auth login`. On macOS gh normally keeps the token in the Keychain
        # and hosts.yml only holds the username. If keyring storage failed at
        # login time, hosts.yml contains the token in plaintext and anything
        # running in the sandbox can read it. Check with `gh auth status`: it
        # should say "(keyring)", not "(<path>/hosts.yml)".
        #
        # Even with the Keychain, the Seatbelt sandbox may deny access to it,
        # in which case auth still fails here. The proper fix is to have the
        # sandbox proxy inject credentials (sandbox.credentials) so the token
        # never needs to be readable from inside the sandbox; remove this entry
        # once that works.
        "~/.config/gh/"
      ];
    };
    settings.permissions.ask = [
      "Bash(jj git push *)"
      "Bash(jj gerrit *)"
      "Bash(jj stack submit *)"
      "Bash(jj stack merge *)"
      "Bash(jj rebase-mine*)"
      "Bash(jj op abandon *)"
      "Bash(jj op integrate *)"
      "Bash(jj op restore *)"
      "Bash(jj op revert *)"
      "Bash(jj bookmark forget)"
      "Bash(jj bookmark delete)"
      "Bash(jj workspace forget)"
      "Bash(jj config set *)"
    ];
  };
}
