# Contributing

`abp-central` holds the reusable workflows and composite actions that every module repo of the
platform calls at `@v1`. A change here reaches every module's CI at once, so the bar for a change
is high and the process is deliberate.

## Reporting bugs and requesting features

Open a GitHub issue. Describe what you expected, what happened, the workflow or action involved,
and a link to the run if you have one. For a **security** issue, don't open an issue: follow
[`SECURITY.md`](SECURITY.md).

## Changing the code

1. **Fork** the repo and work on a branch in your fork.
2. Keep each pull request to one change, and say in its description why it's needed and how you
   tested it.
3. Run the checks below locally. Every one must pass.
4. Open the pull request against `main`. A code owner other than you must approve it. Nobody can
   merge without that review, admins included.

A merged change doesn't reach module repos by itself. Module callers run the workflows at the
`v1` tag, which moves only through `release-tag.yml` with a second admin's approval.

## Checks to run before a pull request

From the repo root:

```bash
actionlint -no-color -ignore SC2086 -ignore SC2129
zizmor -c .github/zizmor.yml --min-severity=medium .
bats tests/
fitness/run.sh .
bats tests/fitness
```

- `actionlint` and `zizmor` are the same checks the `ci.yml` workflow runs. Give `zizmor` a
  GitHub token (`GH_TOKEN`), or its online audits are skipped silently.
- `bats` (bats-core) runs the security tests for the scripts and actions (`tests/README.md`).
- The fitness checks need `yq` v4 and `jq`.

## Rules every change keeps

These are enforced by the tests in `tests/` and by review. A pull request that breaks one is
declined.

- No `${{ }}` inside `run:`. Pass values through the step's `env:` and use `"$VAR"`.
- Checkouts set `persist-credentials: false`, unless a later step needs git access and says why.
- Workflow-level permissions are `contents: read` or `{}`. `id-token: write` only on jobs that
  assume an AWS role.
- Third-party actions are pinned to a full commit SHA. Only this repo's own refs use `@v1`.
- Shared code ships as a composite action (`uses: <org>/abp-central/actions/...@v1`), never as a
  file called by path: reusable workflows run in the caller's workspace.
- Every module job runs `actions/repo-check` first; every AI job also runs `actions/auth-check`.
- The AI jobs stay read-only and keep their tool allowlist (`tests/test_ai_tool_allowlist.bats`).
- Every suppression (`# zizmor: ignore[...]`, `checkov:skip=`) carries a written reason.

## Licensing

See [`LICENSE`](LICENSE). By contributing, you agree that your contributions are licensed under
the Apache-2.0 License.
