import { parseArgs } from "node:util";
import { connect } from "./github.ts";
import { JjFailed, unsyncedBookmarks } from "./jj.ts";
import { merge } from "./merge.ts";
import { DEFAULT_REV, resolve } from "./stack.ts";
import { submit } from "./submit.ts";
import { sync, syncable } from "./sync.ts";

const usage = `usage: jj stack <submit|merge|sync> [REV] [--remote NAME] [--dry-run] [--force-description] [--draft|--ready]

  submit  push trunk()..REV, open or update one PR per change, and stack them on GitHub;
          --draft makes every PR in the stack a draft, --ready marks them ready for review
  merge   merge REV's PR and everything below it, then sync
  sync    fetch, converge divergent changes, rebase onto trunk() and push`;

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    remote: { type: "string", default: "origin" },
    "dry-run": { type: "boolean", default: false },
    "force-description": { type: "boolean", default: false },
    draft: { type: "boolean", default: false },
    ready: { type: "boolean", default: false },
    help: { type: "boolean", short: "h", default: false },
  },
});

const [command, rev = DEFAULT_REV] = positionals;
const { remote } = values;

try {
  if (values.help || !command) {
    console.log(usage);
  } else if (command === "submit") {
    if (values.draft && values.ready) throw new Error("--draft and --ready are mutually exclusive");
    await submit(await connect(remote), resolve(rev), {
      remote,
      dryRun: values["dry-run"],
      forceDescription: values["force-description"],
      draft: values.draft ? true : values.ready ? false : undefined,
    });
  } else if (command === "merge") {
    const above = syncable(rev);
    // GitHub rebases the PRs above the merged one, which diverges from any local rewrite it has not seen.
    const unsynced = unsyncedBookmarks(remote);
    const stale = new Set(above.flatMap((c) => c.bookmarks.filter((b) => unsynced.has(b))));
    if (stale.size > 0) throw new Error(`not in sync with ${remote}, submit them first: ${[...stale].join(", ")}`);
    await merge(await connect(remote), resolve(rev));
    sync(above, remote);
  } else if (command === "sync") {
    // No validation: after a fetch elsewhere the stack may already be divergent, which sync fixes.
    sync(syncable(rev), remote);
  } else {
    throw new Error(`unknown command ${command}\n\n${usage}`);
  }
} catch (error) {
  if (!(error instanceof JjFailed)) console.error(`jj stack: ${error instanceof Error ? error.message : error}`);
  process.exitCode = 1;
}
