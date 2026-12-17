import { parseArgs } from "node:util";
import { ciRevset, refreshCi, refreshCiAfter } from "./ci.ts";
import { connect } from "./github.ts";
import { JjFailed } from "./jj.ts";
import { merge } from "./merge.ts";
import { DEFAULT_REV, resolve } from "./stack.ts";
import { submit } from "./submit.ts";
import { sync, syncable } from "./sync.ts";

const usage = `usage: jj stack <submit|merge|sync|ci> [REV] [--remote NAME] [--dry-run] [--force-description] [--draft|--ready]

  submit  push trunk()..REV, open or update one PR per change, and stack them on GitHub;
          --draft makes every PR in the stack a draft, --ready marks them ready for review
  merge   merge REV's PR and everything below it, then sync
  sync    fetch, converge divergent changes, rebase onto trunk() and push
  ci      store the CI results of the commits in REV for jj log to show; by default your
          pushed changes and trunk(), which submit, merge and sync also refresh`;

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

const [command, rev] = positionals;
const { remote } = values;

try {
  if (values.help || !command) {
    console.log(usage);
  } else if (command === "submit") {
    if (values.draft && values.ready) throw new Error("--draft and --ready are mutually exclusive");
    const gh = await connect(remote);
    await submit(gh, resolve(rev ?? DEFAULT_REV), {
      remote,
      dryRun: values["dry-run"],
      forceDescription: values["force-description"],
      draft: values.draft ? true : values.ready ? false : undefined,
    });
    if (!values["dry-run"]) await refreshCiAfter(gh, remote);
  } else if (command === "merge") {
    const gh = await connect(remote);
    const above = syncable(rev ?? DEFAULT_REV);
    await merge(gh, resolve(rev ?? DEFAULT_REV));
    sync(above, remote);
    await refreshCiAfter(gh, remote);
  } else if (command === "sync") {
    // No validation: after a fetch elsewhere the stack may already be divergent, which sync fixes.
    sync(syncable(rev ?? DEFAULT_REV), remote);
    await refreshCiAfter(await connect(remote), remote);
  } else if (command === "ci") {
    await refreshCi(await connect(remote), rev ?? ciRevset(remote));
  } else {
    throw new Error(`unknown command ${command}\n\n${usage}`);
  }
} catch (error) {
  if (!(error instanceof JjFailed)) console.error(`jj stack: ${error instanceof Error ? error.message : error}`);
  process.exitCode = 1;
}
