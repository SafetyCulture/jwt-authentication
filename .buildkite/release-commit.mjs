// Records a release on GitHub as the release bot: commits the given files to
// the branch with createCommitOnBranch, which GitHub signs, then creates the
// tag on that commit. With no files it tags the expected head instead.
// Exits 3 if the branch has moved past HEAD_OID, so nothing is recorded.
//
// Usage: node release-commit.mjs <tag> [file ...]
// Env: GH_TOKEN, GITHUB_REPOSITORY (owner/name), BRANCH, HEAD_OID, MESSAGE,
//      BODY (optional), GITHUB_API_URL (optional).
import { readFileSync } from "node:fs";

const [tag, ...files] = process.argv.slice(2);
const { GH_TOKEN, GITHUB_REPOSITORY, BRANCH, HEAD_OID, MESSAGE, BODY = "" } = process.env;
const api = process.env.GITHUB_API_URL ?? "https://api.github.com";

for (const [name, value] of Object.entries({ tag, GH_TOKEN, GITHUB_REPOSITORY, BRANCH, HEAD_OID, MESSAGE })) {
  if (!value) {
    console.error(`${name} is not set`);
    process.exit(2);
  }
}

async function call(method, path, body) {
  const res = await fetch(api + path, {
    method,
    headers: {
      Authorization: `Bearer ${GH_TOKEN}`,
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
    },
    body: JSON.stringify(body),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok || json.errors) {
    throw new Error(`${method} ${path} failed with ${res.status}: ${JSON.stringify(json.errors ?? json)}`);
  }
  return json;
}

let sha = HEAD_OID;
if (files.length > 0) {
  const query = "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }";
  const input = {
    branch: { repositoryNameWithOwner: GITHUB_REPOSITORY, branchName: BRANCH },
    expectedHeadOid: HEAD_OID,
    message: { headline: MESSAGE, body: BODY },
    fileChanges: {
      additions: files.map((path) => ({ path, contents: readFileSync(path).toString("base64") })),
    },
  };
  try {
    const out = await call("POST", "/graphql", { query, variables: { input } });
    sha = out.data.createCommitOnBranch.commit.oid;
  } catch (err) {
    if (/Expected branch to point to/.test(err.message)) {
      console.error(`${BRANCH} has moved past ${HEAD_OID}`);
      process.exit(3);
    }
    throw err;
  }
}

await call("POST", `/repos/${GITHUB_REPOSITORY}/git/refs`, { ref: `refs/tags/${tag}`, sha });
console.log(sha);
