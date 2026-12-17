import { setTimeout as sleep } from "node:timers/promises";
import { type Repo, findPullRequest, findStack } from "./github.ts";
import type { Entry } from "./stack.ts";

/**
 * Merges the PR of the stack's top change, and with it every PR below. GitHub goes
 * through the merge queue when the base branch has one. Pinning `sha` to the local
 * commit makes GitHub merge exactly what jj shows, or refuse.
 */
export async function merge(gh: Repo, stack: Entry[]): Promise<void> {
  const { octokit, owner, repo, mergeMethod } = gh;
  const top = stack[stack.length - 1];
  const pr = await findPullRequest(gh, top.branch);
  if (!pr) throw new Error(`${top.branch} has no open PR; run submit first`);
  if (pr.headSha !== top.commitId) throw new Error(`#${pr.number} is not at ${top.commitId.slice(0, 12)}; run submit first`);

  // GitHub only merges the PRs below along with this one if they share its GitHub stack.
  // Otherwise it merges this PR into its base branch, which is another PR's branch.
  if (stack.length > 1) {
    const wanted = [...(await Promise.all(stack.slice(0, -1).map((c) => findPullRequest(gh, c.branch)))), pr];
    const ghStack = await findStack(gh, pr.number);
    if (!ghStack || wanted.some((p, i) => p?.number !== ghStack.open[i])) {
      throw new Error(`#${pr.number} is not stacked on GitHub on top of the PRs below it, so GitHub would merge it into ${pr.base}; run submit first`);
    }
  }

  const pull_number = pr.number;
  const response = await octokit
    .request("PUT /repos/{owner}/{repo}/pulls/{pull_number}/merge-async", {
      owner,
      repo,
      pull_number,
      sha: top.commitId,
      merge_method: mergeMethod,
    })
    .catch((error) => {
      if (error.status === 409) return error.response;
      throw error;
    });
  const uuid: string | undefined = response.data.details?.uuid ?? response.data.uuid;
  console.log(`requested merge of #${pull_number}`);

  let result = response.data;
  while (uuid && result.status === "pending") {
    await sleep(2000);
    ({ data: result } = await octokit.request("GET /repos/{owner}/{repo}/pulls/{pull_number}/merge-async/{uuid}", {
      owner,
      repo,
      pull_number,
      uuid,
    }));
  }
  if (result.status === "failed") throw new Error(`GitHub could not merge #${pull_number}: ${result.details?.message}`);

  if (result.status === "enqueued") console.log(`#${pull_number} is in the merge queue`);
  let mergeCommit: string;
  for (;;) {
    const { data } = await octokit.request("GET /repos/{owner}/{repo}/pulls/{pull_number}", { owner, repo, pull_number });
    if (data.merged && data.merge_commit_sha) {
      mergeCommit = data.merge_commit_sha;
      break;
    }
    if (data.state === "closed") throw new Error(`#${pull_number} was closed without merging`);
    await sleep(5000);
  }
  console.log(`merged #${pull_number}`);
  await waitForRestack(gh, pull_number, mergeCommit);
}

/**
 * Waits until GitHub has rebased the PRs left in the merged PR's stack onto the merge,
 * which it does a few seconds after merging. Syncing before then pushes over branches
 * that GitHub is about to rewrite, and the push fails.
 */
async function waitForRestack(gh: Repo, merged: number, mergeCommit: string): Promise<void> {
  const { octokit, owner, repo } = gh;
  let waiting = (await findStack(gh, merged))?.open ?? [];
  if (waiting.length === 0) return;
  console.log(`waiting for GitHub to restack ${waiting.map((n) => `#${n}`).join(", ")}`);
  const deadline = Date.now() + 120_000;
  for (;;) {
    const restacked = await Promise.all(
      waiting.map(async (pull_number) => {
        const { data: pr } = await octokit.request("GET /repos/{owner}/{repo}/pulls/{pull_number}", {
          owner,
          repo,
          pull_number,
        });
        if (pr.state !== "open") return true;
        const { data } = await octokit.request("GET /repos/{owner}/{repo}/compare/{basehead}", {
          owner,
          repo,
          basehead: `${mergeCommit}...${pr.head.sha}`,
        });
        return data.status === "ahead" || data.status === "identical";
      }),
    );
    waiting = waiting.filter((_, i) => !restacked[i]);
    if (waiting.length === 0) return;
    if (Date.now() > deadline) {
      console.warn(`GitHub has not restacked ${waiting.map((n) => `#${n}`).join(", ")}; syncing anyway`);
      return;
    }
    await sleep(2000);
  }
}
