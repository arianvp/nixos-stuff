import type { Repo } from "./github.ts";
import { changes, query } from "./jj.ts";

/** Your pushed changes that have not landed, and the tip of trunk. */
export const ciRevset = (remote: string) =>
  `(::remote_bookmarks(remote=exact:${JSON.stringify(remote)}) & mine() & mutable()) | trunk()`;

type Rollup = "SUCCESS" | "FAILURE" | "ERROR" | "PENDING" | "EXPECTED";

const groups: Record<string, Rollup[]> = {
  ci_success: ["SUCCESS"],
  ci_failure: ["FAILURE", "ERROR"],
  ci_pending: ["PENDING", "EXPECTED"],
};

/** GitHub's combined result of the check runs and commit statuses of each commit it knows. */
async function rollups({ octokit, owner, repo }: Repo, commitIds: string[]): Promise<Map<string, Rollup>> {
  const result = new Map<string, Rollup>();
  for (let start = 0; start < commitIds.length; start += 100) {
    const batch = commitIds.slice(start, start + 100);
    const fields = batch.map((_, i) => `c${i}: object(oid: $c${i}) { ... on Commit { statusCheckRollup { state } } }`);
    const params = batch.map((_, i) => `$c${i}: GitObjectID!`);
    const data = await octokit.graphql<{
      repository: Record<string, { statusCheckRollup: { state: Rollup } | null } | null>;
    }>(
      `query($owner: String!, $repo: String!, ${params.join(", ")}) {
        repository(owner: $owner, name: $repo) { ${fields.join("\n")} }
      }`,
      { owner, repo, ...Object.fromEntries(batch.map((id, i) => [`c${i}`, id])) },
    );
    batch.forEach((id, i) => {
      const state = data.repository[`c${i}`]?.statusCheckRollup?.state;
      if (state) result.set(id, state);
    });
  }
  return result;
}

/**
 * Stores the CI result of the commits in `revset` in the repo config, as the template
 * aliases ci_success, ci_failure and ci_pending. Each is a string of the commit IDs and
 * the change IDs of the commits in that state, so a change rewritten since it was pushed
 * can still show the result of its pushed version; commit IDs are hex and change IDs are
 * k-z, so neither is ever found inside the other. jj templates cannot ask GitHub
 * themselves, so `jj log` shows what the last run found.
 */
export async function refreshCi(gh: Repo, revset: string): Promise<void> {
  const commits = changes(revset);
  const states = await rollups(gh, commits.map((c) => c.commitId));
  for (const [alias, wanted] of Object.entries(groups)) {
    const ids = commits
      .filter((c) => wanted.includes(states.get(c.commitId)!))
      .flatMap((c) => [c.commitId, c.changeId]);
    query("config", "set", "--repo", `template-aliases.${alias}`, `'"${ids.join(" ")}"'`);
  }
}

/** Refreshes the CI results after another command, which a failure here must not fail. */
export async function refreshCiAfter(gh: Repo, remote: string): Promise<void> {
  try {
    await refreshCi(gh, ciRevset(remote));
  } catch (error) {
    console.error(`jj stack: could not refresh CI results: ${error instanceof Error ? error.message : error}`);
  }
}
