# Agent Instructions

abp-central is the **trust anchor**. Every module repo's CI calls the reusable workflows and
composite actions here (`@v1`), so any change fans out to the whole fleet the moment `v1` moves.
Read [README.md](README.md) for the workflow interfaces, the caller pattern, and the
`.config/` contract; it applies to an agent exactly as written for a human. For the security
scripts, read [tests/README.md](tests/README.md).

## What an agent must get right

These names and behaviours are load-bearing across repos. Nothing in this repo's CI catches
them breaking:

1. **Don't rename the `static-tests` / `functional-tests` jobs or their `name:`.** The org
   rulesets (managed in the platform's control-plane repo) require the status-check contexts
   `static-tests / Static Tests` and `functional-tests / Functional Tests`. They are made of
   the caller's job id plus this repo's job `name:`. Rename either and **no module repo can
   merge to `main`**.
2. **Don't rename the workflow files that assume AWS roles.**
   `tf-module-functional-tests.yml` and the two `tf-module-ai-*.yml` filenames are baked into
   every module's IAM trust policy as `job_workflow_ref`
   (created by the platform's control plane, mirrored in `docs/oidc-trust-policy.json` and `docs/oidc-trust-policy-ai-review.json`).
   A rename makes OIDC federation fail at run time in every module account, with no plan-time
   signal.
3. **Never expand untrusted text with `${{ }}` inside `run:`.** Step outputs that carry PR
   content (diffs, tool output, file contents), `github.event.*` text and `head_ref` must
   reach scripts via `env:`; inline, PR text becomes shell that runs in every module's CI.
   zizmor reports step-output injection only at **info** level,
   which CI's `--min-severity=medium` hides. Run
   `zizmor --persona=auditor <file>` locally on anything you touch.
4. **Interface changes need the callers updated too.** New *required* inputs or secrets,
   removed inputs, or changed job names break every caller. The callers are the templates in
   `terraform-aws-template/.github/workflows/` plus every existing module repo. Prefer
   optional inputs with defaults. A genuinely breaking change needs a new major tag (`v2`) per
   README "Breaking Change Process".
5. **Composite actions are pinned `@v1` inside the workflows.** Testing a workflow from a
   branch (`...tf-module-static-tests.yml@my-branch`) still runs the *released* actions. To
   test an action change before release, point the workflow's `uses:` at your branch
   temporarily, and revert it before merging.
6. **Pin third-party actions to a full commit SHA with a matching `# vX.Y.Z` comment**
   (`.github/zizmor.yml` policy). Same-repo actions stay ref-pinned (`@v1`).
7. **Tool versions are pinned in `env:` (`TFLINT_VERSION`, `CHECKOV_VERSION`, ...) and the
   jobs run on `ubuntu-latest`.** A runner image change can break an old pin with no change
   here: the move to ubuntu-26.04 (Python 3.14) made checkov 3.2.x segfault. When you bump a
   pin, run the old and new versions against the existing module repos and compare failed
   checks before release.
8. **The AI workflows' injection controls are structural; keep all of them**
   (detection, such as the guardrail and the system prompt, is defence in depth, not the control):
   - agent mode, with no `track_progress`: tag mode rebuilds the prompt and adds tools;
   - the prompt comes only from `actions/ai-context`;
   - `--tools` and `--allowedTools "Read,Grep,Glob"`, the disallow list, `--strict-mcp-config`
     and `--setting-sources user`, plus the "Remove repo-provided agent config" step (repo
     `.claude/` hooks run shell outside any tool allowlist);
   - `github_token: ${{ github.token }}`, never the App token;
   - the comment posted only by `actions/ai-comment`.

   `tests/test_ai_tool_allowlist.bats` fails if any of these drifts. When you bump the
   `claude-code-action` pin, re-read its mode detection and tool defaults, and watch the run-time
   tool check ("AI output controls" in the job summary) on the first live run.

## Verifying a change

- **Fitness (framework tenets):** `fitness/run.sh .` and `bats tests/fitness` (needs `yq` v4).
  The `fitness` job (`.github/workflows/fitness.yml`) runs both on every PR. Today's checks:
  `app-token-scope` (F2) and `ai-read-only` (F5, allowlist in `fitness/ai-write-allowlist.json`).
  Not a required check yet (it becomes required once it has run clean for a week). Humans own `fitness/`: don't
  edit a check, its fixtures or the allowlist to make a finding go away.
- **Local:**
  - `actionlint` on the changed workflows;
  - `zizmor --persona=auditor` on the changed files;
  - for any change under `.github/scripts/` or `actions/`, or to the AI workflows, the matching
    bats file (`bats tests/`). CI does **not** run the bats tests; they are security-review
    evidence.
- **CI (`ci.yml`, actionlint + zizmor) is a required check** on `main` (`abp-central-protection`). Both jobs start on every PR but lint only when workflows,
  composite actions or `.github/zizmor.yml` change (step "Decide scope"). A finding blocks the merge. Still judge your change by comparing the
  finding set before and after. Same-repo `uses:` lines and the `.github/zizmor.yml` policy key
  name the owner literally (`aws-ia/abp-central`); a fork in another org changes them together.
- **End to end:** after release, open or reopen a PR in a real module repo. `gh run rerun`
  keeps the reusable-workflow SHA resolved for the original run, so it does **not** pick up a
  moved `v1`.

## Releasing — admins only

Release tags move **only** through `.github/workflows/release-tag.yml`: an admin dispatches it
on `main`, a second admin approves the run in the `release` environment, `scripts/check-release-gate.sh` checks the actor, the
environment, the tag and that the target is on `main`, and the release App moves the tag (it's
the tag ruleset's only bypass; nobody can push `v*` tags). Major tags (`v1`, `v2`) are created
or moved; exact versions (`v1.4.0`) are created once. An admin runs:

```bash
gh workflow run release-tag.yml -R aws-ia/abp-central -f tag=v1
```

`target` defaults to `main`'s head; pass `-f target=<full SHA on main>` to roll back. Do not
move tags yourself. Moving `v1` changes CI for every module repo at once; prepare the
command and the before/after evidence, and let an admin run it. Record the change under
`[Unreleased]` in `CHANGELOG.md`.

## Keep it publishable

This repo is public and meant to be readable by anyone. Keep org names, internal review names,
ticket IDs and personal handles out of it, and keep the README title org-neutral
(`aws-ia/abp-central`). The functional-test pre-helper runs with the module's
functional-test role, by design: don't document it as narrower.
