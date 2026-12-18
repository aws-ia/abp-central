# aws-ia/abp-central — Central Reusable Workflows

Central repository hosting reusable GitHub Actions workflows, composite actions, and default configurations for all Terraform module repos in your GitHub organization.

## Repository Layout

```
.github/workflows/          Reusable workflow definitions (workflow_call trigger)
  tf-module-static-tests.yml
  tf-module-functional-tests.yml
  tf-module-ai-review.yml
  tf-module-ai-issue-triage.yml
  tf-module-ai-tenet-review.yml
  tf-module-publication.yml
actions/                    Composite actions for shared pipeline steps
  repo-check/               Repo property gate: first step of every module job (tier=protected, module rules in force)
  auth-check/               AI workflows: only trusted human actors (bots refused)
  ai-context/               AI workflows: Claude's prompt, untrusted text sanitised + nonce-wrapped
  ai-comment/               AI workflows: run-time tool check, output cleaning, the one comment
  ai-tenet-review/          Tenet reviewer: tenets from the default branch, tool-less Converse call, verdict validation, labels, override
  suppression-diff/         Detects weakened security suppressions in PRs
  codeowners-check/         Validates CODEOWNERS file presence and modifications
  config-resolver/          Resolves tool config with fallback to defaults
defaults/                   Default tool configurations (fallback when module has none)
  .checkov.yml              Base Checkov config
  .tflint.hcl              Base tflint rules
  .mdlrc                   Base markdown lint rules
  .terraform-docs.yaml     Base terraform-docs formatter config
  .ash.yaml                Base ASH scanner config
docs/                       Additional documentation (OIDC trust policy, etc.)
fitness/                    Fitness checks: each enforces one framework tenet on this repo's workflows
rulesets/                   Branch and tag rulesets for this repo
scripts/                    Utility scripts
tests/                      bats tests for the actions, scripts and fitness checks
```

**Framework tenet IDs.** Comments, fitness findings and tests cite the platform's framework
tenets by ID (`F1`, `F2`, `F5`, ...). The tenets are kept in the platform's internal design
records, which aren't published here. Where an ID matters to the code, the rule is stated
next to it: each check in `fitness/checks/` names its rule in its header, for example
"ai-read-only: Claude is read-only (framework tenet F5)".

## Available Reusable Workflows

### TF Module — Static Tests

**File:** `.github/workflows/tf-module-static-tests.yml`
**Purpose:** Runs linting, validation, and security scanning on every pull request.

#### Inputs

| Input | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `terraform-version` | `string` | No | `"1.17.2"` | Terraform CLI version to install (pinned to the latest stable when set; the template callers pass the same) |
| `run-build-step` | `boolean` | No | `false` | Run `make all` before Terraform commands |

#### Outputs

| Output | Description |
|--------|-------------|
| `result` | Overall test result: `pass` or `fail` |

#### Secrets

None required. This workflow does not use AWS credentials.

#### Permissions

```yaml
permissions:
  contents: read
  pull-requests: write
```

---

### TF Module — Functional Tests

**File:** `.github/workflows/tf-module-functional-tests.yml`
**Purpose:** Runs end-to-end Terraform deploy/test/destroy using OIDC-federated AWS credentials.

#### Inputs

| Input | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `terraform-version` | `string` | No | `"1.17.2"` | Terraform CLI version to install (pinned to the latest stable when set; the template callers pass the same) |
| `run-build-step` | `boolean` | No | `false` | Run `make all` before Terraform commands |
| `aws-region` | `string` | No | `"us-east-1"` | Primary AWS region for functional tests |

#### Outputs

| Output | Description |
|--------|-------------|
| `result` | Overall test result: `pass` or `fail` |

#### Secrets

| Secret | Required | Description |
|--------|----------|-------------|
| `AWS_OIDC_ROLE_ARN` | Yes | IAM role ARN for OIDC federation into the test account |

#### Permissions

```yaml
permissions:
  id-token: write
  contents: read
```

#### Authorization

The approval gate is in this workflow, not in the caller (a caller can't be trusted to gate itself). The `functional-tests` job runs in the caller repo's `functional-test` environment, which abp-bootstrap creates for every module (required reviewers: the module's maintainers and the admin team; self-review blocked; no admin bypass), so GitHub holds the job until a second person approves. The functional-test role trusts only tokens whose `sub` ends in `:environment:functional-test`, so a run that skips the environment gets no AWS credentials, whatever the caller does. The "Authorization" step then refuses every trigger other than `pull_request` and `workflow_dispatch`, and the next step marks the caller's `functional-tests / approval` status as approved. Fork PRs get no OIDC token at all. Callers stamped before this change still have their own `approve` job in the same environment, so they're asked to approve twice until their `ci.yml` drops it.

---

### TF Module — AI Review

**File:** `.github/workflows/tf-module-ai-review.yml`
**Purpose:** Runs an advisory Claude code review on a pull request, on demand. Claude runs on **Amazon Bedrock** via OIDC (no Anthropic API key) using a dedicated least-privilege GitHub App.

#### Inputs

| Input | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `aws-region` | `string` | No | `"us-east-1"` | AWS region for the Bedrock `InvokeModel` calls |
| `model` | `string` | No | `"us.anthropic.claude-sonnet-4-6"` | Bedrock model — must be a cross-region inference profile ID (bare on-demand IDs fail) |
| `prompt` | `string` | No | `"/code-review"` | **Deprecated, ignored.** The review prompt is fixed in `actions/ai-context`; the input stays so existing callers remain valid (a non-default value logs a notice) |
| `max-turns` | `number` | No | `15` | Cap on Claude's agentic turns (cost control) |

#### Outputs

| Output | Description |
|--------|-------------|
| `result` | Overall result: `pass` or `fail` |

#### Secrets

| Secret | Required | Description |
|--------|----------|-------------|
| `AWS_BEDROCK_ROLE_ARN` | Yes | IAM role ARN for OIDC federation into the Bedrock account (provisioned by abp-bootstrap's `module-infra` Terraform root and written back automatically) |
| `BEDROCK_GUARDRAIL_ID` | Yes | Bedrock Guardrail ARN applied on every `InvokeModel` call (account-specific) |
| `BEDROCK_GUARDRAIL_VERSION` | No | Published Guardrail version (defaults to `1` if unset) |
| `CLAUDE_APP_ID` | Yes | Dedicated Claude GitHub App ID (org-level, least-privilege — not CI_App) |
| `CLAUDE_APP_PEM` | Yes | Dedicated Claude GitHub App private key (org-level) |

#### Permissions

```yaml
permissions: {}          # workflow level
jobs:
  ai-review:
    permissions:
      id-token: write    # OIDC -> Bedrock
      contents: read     # repo gate, checkout, claude-code-action (read only)
```

The `GITHUB_TOKEN` never posts. The one review comment is posted by `actions/ai-comment` with the
Claude App token, which is scoped to the current repository (`repositories:`) with
`contents: read`, `pull-requests: write`, `issues: read`. The callers may grant more (for
example `pull-requests: write`, `actions: read`); a reusable workflow may ask for less.

#### Prompt-injection hardening

Claude reads text that anyone can write (PR title and body, comments, the diff, repo files), so
the workflow relies on structural controls, not on detection:

| Control | Where |
|---|---|
| **Agent mode.** No `track_progress`, so `claude-code-action` uses the workflow's prompt verbatim and adds no tools or tracking comment of its own | the Claude step |
| **Untrusted input nonce-wrapped.** Title, body, trigger comment, earlier comments, reviews, review comments, the diff and the file list are each wrapped in `<untrusted-NONCE …>` … `</untrusted-NONCE>`. The nonce is 128 random bits per run, and any copy of the tag inside the text becomes `[removed]`. Hidden content (HTML comments, invisible and bidi characters) is stripped from text; in the diff it is kept, with invisible characters made visible as `[U+XXXX]`. The diff runs with `--no-ext-diff --no-textconv` | `actions/ai-context` |
| **Tool allowlist.** `--tools "Read,Grep,Glob"` restricts the built-in set, and `--allowedTools` pre-approves the same three. Bash, web, edit/write, subagents, tasks, `mcp__*` and reads of `.git/`, `/proc` and runner temp are disallowed by name. `--strict-mcp-config` ignores a repo `.mcp.json`. Claude has **no posting tool** | `claude_args` |
| **No repo-provided agent config.** `--setting-sources user` keeps the repo's `.claude/` settings and hooks (shell commands outside any tool allowlist) and its `CLAUDE.md` out. A step after checkout also deletes `.claude/`, `.claude.json`, `.mcp.json`, `CLAUDE.md`, `CLAUDE.local.md` and `.ripgreprc` | `claude_args` + "Remove repo-provided agent config" |
| **Run-time tool check.** The `init` message in the execution file must list only Read/Grep/Glob/LS and no MCP server, or nothing from the model is posted (fail closed) | `actions/ai-comment/check-tools.sh` |
| **Output cleaning before posting.** `@mentions` neutralised (zero-width space), secret-shaped strings redacted (a documented gitleaks subset), length capped at 60,000 characters | `actions/ai-comment/clean-comment.sh` |
| **No App token in Claude's process.** The action gets the read-only `github.token`; checkouts don't persist credentials | the workflow |

What is **not** wrapped: repo files Claude opens with `Read`/`Grep`. They arrive as tool results,
which the workflow can't wrap; the read-only tools, the output cleaning and the Guardrail bound
them.

#### Authorization

The reusable workflow performs its own authorization check (`actions/auth-check`): the commenter's real repository permission must be `admin`, `maintain` or `write`, and bot accounts are always rejected. `author_association` is not trusted (it admitted read-level org members). This check lives in the central repo and cannot be bypassed by editing the caller. This both prevents fork drive-by commenters from spending Bedrock credentials and keeps untrusted code from triggering the App token.

#### Guardrail enforcement

The Bedrock Guardrail is applied per-request via `ANTHROPIC_CUSTOM_HEADERS` **and** required by the IAM role's `bedrock:GuardrailIdentifier` condition. Dropping the headers therefore fails the model call closed rather than running unguarded. The guardrail definition lives in abp-bootstrap at `modules/module-aws/identity/bedrock-guardrail.json` and is provisioned per-account by the `module-infra` Terraform root. All filters are on BLOCK, and a definition change publishes a new guardrail version.

---

### TF Module — AI Issue Triage

**File:** `.github/workflows/tf-module-ai-issue-triage.yml`
**Purpose:** Advisory triage of a GitHub **issue** (not a PR). Classifies the issue, assesses whether it's valid/applicable, and outlines a high-level fix path — as a single comment. Read-only (`contents: read`, `issues: write`); creates no branches or PRs.

**Trigger:** `@claude` on an **issue** (the issue analogue of `@claude` on a PR). The caller gates on `! github.event.issue.pull_request` so it never overlaps the PR review caller.

Same secrets, auth gate (with permission fallback), Bedrock/guardrail setup and prompt-injection
hardening as the review workflow. The issue's title, body and comments are in the nonce-wrapped
prompt, so Claude needs no `gh` or `git` commands: its tools are Read, Grep and Glob, and
`actions/ai-comment` posts the one triage comment with the App token (`issues: write`).

---

### TF Module — AI Tenet Review

**File:** `.github/workflows/tf-module-ai-tenet-review.yml`
**Purpose:** One question for an issue or PR: given the module's own `TENETS.md` on the default
branch, should this be done at all? One comment with a typed verdict (`aligned`, `conflicts`,
`needs-decision`), the cited tenet and its quoted text, and one `vision:*` label set by code.
Advisory.

**Triggers** (caller `claude-tenet-review.yml`): automatic on `issues.opened` for trusted authors;
`/tenet-check` (first line) on an issue or PR, by a trusted actor; `/vision-override <reason>` by
an admin or maintainer (deterministic: no model, no AWS). There is no PR-event trigger.

**How it differs from review and triage:** no `claude-code-action` and no checkout. One Bedrock
Converse call from `actions/ai-tenet-review`, with no `toolConfig` (checked per run by
`actions/ai-comment/check-converse.sh`), the guardrail on every call, and the untrusted request in
a `guardContent` block. The JSON verdict is validated by code against the tenet file: an unknown
verdict, an unknown tenet ID or a quote that isn't the tenet's text posts a fixed notice instead.
Same secrets and Bedrock role as the other AI workflows (the role's trust lists this file).

---

### TF Module — Publication

**File:** `.github/workflows/tf-module-publication.yml`
**Purpose:** Creates a GitHub release from the `VERSION` file on push to `main`.

If `VERSION` is `v0.0.0` (the template placeholder a new module repo starts with), the run ends green with a notice and publishes nothing: no tag, release, attestation or `publication` approval request. To release, bump `VERSION` and add a matching `CHANGELOG.md` entry.

#### Inputs

None required.

#### Outputs

| Output | Description |
|--------|-------------|
| `version` | Published version string read from the `VERSION` file (empty when nothing was published, e.g. for `v0.0.0`) |

#### Secrets

| Secret | Where | Purpose |
|--------|-------|---------|
| `RELEASE_DEPLOY_KEY` | module repo, `publication` **environment** secret (not a repo or org secret) | Private half of the repo's write deploy key. Publication pushes the release tag with it, because the `module-release-tags` org ruleset lets only deploy keys create tags. Optional: without it, the tag is created with `GITHUB_TOKEN`, which that ruleset refuses. An ABP platform administrator adds the deploy key and this secret when the repo is onboarded. |

The release itself is created with the default `GITHUB_TOKEN` (`gh release create --verify-tag`).

#### Permissions

```yaml
permissions:
  contents: write
```

---

## Versioning Strategy

Before GA there is **one** release ref: the floating tag `v1`. This is the trust-anchor model
of framework tenet F1; it moves only through `release-tag.yml`, with a second admin's approval. A semver or GA release model will supersede it later.

| Tag | Behavior |
|-----|----------|
| `v1` | Floating. Points at the reviewed `main` commit the owner released. Every module caller uses it. |

There are no semver tags (`v1.2.0`) and no `latest` tag yet. Don't create them, and don't call
the workflows at any other ref.

**How a release works:**

1. A change merges to `main` here (two-person review, no bypass).
2. The owner moves `v1` to it. Nothing moves the tag automatically.
3. Module repos pick it up on their next **new** run. `gh run rerun` keeps the workflow SHA from
   the original run, so trigger a new run to verify.

Moving `v1` changes CI for every module repo at once.

**Usage** (module callers are stamped from the template with this ref):

```yaml
uses: aws-ia/abp-central/.github/workflows/tf-module-static-tests.yml@v1
```

Composite actions are called the same way: `uses: aws-ia/abp-central/actions/<name>@v1`.

## Caller Workflow Pattern

Module repos invoke centralized pipelines via thin caller YAML files (~10 lines). Place these in your module repo at `.github/workflows/`.

### Static Tests Caller

**File:** `.github/workflows/static-tests.yml`
**Trigger:** Runs automatically on every pull request to `main`.

```yaml
name: Static Tests
on:
  pull_request:
    branches: [main]
jobs:
  static-tests:
    uses: aws-ia/abp-central/.github/workflows/tf-module-static-tests.yml@v1
    with:
      terraform-version: "1.17.2"
    secrets: inherit
```

### Functional Tests Caller

**File:** `.github/workflows/functional-tests.yml`
**Trigger:** Runs when an authorized user posts `/do-e2e-tests` as a PR comment, or via manual dispatch.

```yaml
name: Functional Tests
on:
  issue_comment:
    types: [created]
  workflow_dispatch:
jobs:
  functional-tests:
    if: >
      (github.event_name == 'issue_comment' &&
       github.event.issue.pull_request &&
       contains(github.event.comment.body, '/do-e2e-tests') &&
       contains(fromJSON('["OWNER", "MEMBER", "COLLABORATOR"]'), github.event.comment.author_association)) ||
      github.event_name == 'workflow_dispatch'
    uses: aws-ia/abp-central/.github/workflows/tf-module-functional-tests.yml@v1
    with:
      terraform-version: "1.17.2"
    secrets: inherit
```

**Re-triggering:** If functional tests fail, post `/do-e2e-tests` again as a new comment. Each re-trigger runs against the latest commit on the PR branch.

### AI Review Caller

**File:** `.github/workflows/claude.yml`
**Trigger:** Runs when an authorized user posts a PR comment containing `/claude-review` or `@claude`. Handles both top-level (`issue_comment`) and line-level (`pull_request_review_comment`) comments. This caller is intentionally byte-identical across module repos so a bot can bump `@v1` everywhere at once.

```yaml
name: Claude
on:
  issue_comment:
    types: [created]
  pull_request_review_comment:
    types: [created]
jobs:
  claude:
    if: >
      github.event.comment.user.type != 'Bot' &&
      ( github.event.issue.pull_request || github.event_name == 'pull_request_review_comment' ) &&
      ( contains(github.event.comment.body, '/claude-review') ||
        contains(github.event.comment.body, '@claude') )
    uses: aws-ia/abp-central/.github/workflows/tf-module-ai-review.yml@v1
    secrets: inherit
```

The author-association gate lives in the reusable workflow, so unauthorized commenters are rejected there even though the `if` above does not check it.

### Issue Triage Caller

**File:** `.github/workflows/claude-triage.yml`
**Trigger:** `@claude` on an **issue** (not a PR).

```yaml
jobs:
  triage:
    if: >
      github.event.comment.user.type != 'Bot' &&
      ! github.event.issue.pull_request &&
      contains(github.event.comment.body, '@claude')
    uses: aws-ia/abp-central/.github/workflows/tf-module-ai-issue-triage.yml@v1
    secrets: inherit
```

### Tenet Review Caller

**File:** `.github/workflows/claude-tenet-review.yml`
**Trigger:** an opened issue, or a comment starting with `/tenet-check` or `/vision-override`.

```yaml
on:
  issues:
    types: [opened]
  issue_comment:
    types: [created]
jobs:
  tenet-review:
    if: >
      ( github.event_name == 'issues' && github.event.issue.user.type != 'Bot' ) ||
      ( github.event_name == 'issue_comment' &&
        github.event.comment.user.type != 'Bot' &&
        ( startsWith(github.event.comment.body, '/tenet-check') ||
          startsWith(github.event.comment.body, '/vision-override') ) )
    uses: aws-ia/abp-central/.github/workflows/tf-module-ai-tenet-review.yml@v1
    secrets: inherit
```

#### Comment routing (both Claude callers share `issue_comment`)

The `github.event.issue.pull_request` field is the seam — present on PR comments, absent on issue comments — so exactly one caller fires:

| Comment on | Body contains | Routes to |
|---|---|---|
| PR | `@claude` / `/claude-review` | review (`claude.yml`) |
| Issue | `@claude` | triage (`claude-triage.yml`) |
| Issue or PR | first line `/tenet-check` or `/vision-override <reason>` | tenet review (`claude-tenet-review.yml`) |

Both are read-only: Claude comments, but never pushes commits, creates branches or opens PRs. There is no write mode.

Bot-authored comments never trigger either of them (`user.type != 'Bot'`), preventing self-trigger loops.

### Publication Caller

**File:** `.github/workflows/publication.yml`
**Trigger:** Runs on push to `main` when the `VERSION` file changes, or via manual dispatch.

```yaml
name: Publication
on:
  push:
    branches: [main]
    paths: ['VERSION']
  workflow_dispatch:
jobs:
  publish:
    uses: aws-ia/abp-central/.github/workflows/tf-module-publication.yml@v1
    secrets: inherit
```

## Configuration Contract

### The `.config/` Directory

Module repos customize tool behavior and hook into workflow execution via the `.config/` directory. When a config file is absent, workflows fall back to the corresponding file in the central repo's `defaults/` directory.

#### Directory Structure

```
.config/
├── .checkov.yml                          # Checkov suppressions and settings
├── .tflint.hcl                           # tflint rules and plugin config
├── .mdlrc                                # Markdown lint rule exclusions
├── .terraform-docs.yaml                  # terraform-docs formatter settings
├── .ash.yaml                             # ASH scanner config (optional)
├── static_tests/
│   ├── pre-entrypoint-helpers.sh         # Runs before static tests
│   └── post-entrypoint-helpers.sh        # Runs after static tests
└── functional_tests/
    ├── pre-entrypoint-helpers.sh         # Runs before functional tests
    └── post-entrypoint-helpers.sh        # Runs after functional tests
```

#### Config Resolution Behavior

| Scenario | Behavior |
|----------|----------|
| `.config/<file>` exists in module repo | Module's config is used |
| `.config/<file>` missing from module repo | Falls back to `defaults/<file>` from central repo |
| Both module config and default missing | Workflow fails with a clear error |
| Malformed config file | Tool-specific error propagates (Checkov/tflint report their own parse errors) |

The `config-resolver` composite action handles this logic for each tool config file.

### Helper Script Interface

Helper scripts allow module authors to run custom setup/teardown logic before and after test execution without modifying the reusable workflows.

#### Supported Hook Points

| Hook | Path | Workflow |
|------|------|----------|
| Pre static tests | `.config/static_tests/pre-entrypoint-helpers.sh` | Static Tests |
| Post static tests | `.config/static_tests/post-entrypoint-helpers.sh` | Static Tests |
| Pre functional tests | `.config/functional_tests/pre-entrypoint-helpers.sh` | Functional Tests |
| Post functional tests | `.config/functional_tests/post-entrypoint-helpers.sh` | Functional Tests |

#### Execution Rules

- Scripts are **optional** — if not present, the step is skipped silently
- Scripts must be valid shell scripts (executed with `bash`)
- A non-zero exit code from a **pre-entrypoint** helper fails the workflow immediately
- A non-zero exit code from a **post-entrypoint** helper fails the workflow, but prior test results are preserved in outputs
- Start and completion of each helper is logged for auditability

#### Helper Script Sandboxing

Helper scripts run in **isolated job steps** with restricted permissions:

| Context | AWS Credentials | GitHub Token |
|---------|----------------|--------------|
| Static tests — pre/post helpers | **None** (explicitly cleared) | Read-only |
| Functional tests — pre helper | The module's **functional-test role** (same role as `terraform test`; its permissions are set by the module owner) | Read-only |
| Functional tests — post helper | **None** (explicitly cleared) | Read-only |

Key security properties:
- Helper steps are separate from steps that hold elevated GitHub token permissions
- AWS environment variables (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`) are explicitly set to empty strings in steps that should not have AWS access
- The functional-test pre-helper runs with the module's functional-test role, at the same trust tier as `terraform test` (both are module-author code). It is **not** narrower than the test itself, and the platform attaches no permissions to that role: the module owner scopes it (template `CONTRIBUTING.md` "Functional-test role permissions"; by design)
- Helper scripts cannot access credentials from adjacent steps

## Tag Protection and Release Process

### Tag protection

The org ruleset `abp-central-tag-protection` (`rulesets/abp-central-tag-protection.json`)
covers `refs/tags/v*`. It blocks creating, updating and deleting those tags for everyone. Its
only bypass actor is the release App, whose key only `release-tag.yml` can read, after a second
admin approves the run. No person can bypass it.

### Releasing (owner only)

Move `v1` to the reviewed `main` head (a second admin then approves the run in the `release`
environment):

```bash
gh workflow run release-tag.yml -R aws-ia/abp-central -f tag=v1
```

To roll back, pass `-f target=<full SHA of an earlier main commit>`. The workflow moves the tag in
one atomic update; it never deletes and re-creates it (every caller would break in the gap). Before you move it,
collect the before/after evidence `AGENT.md` ("Releasing") lists.

### Breaking changes

Pre-GA, a breaking change to a workflow interface (an input removed, a required input added,
a job or role-assuming workflow file renamed) breaks every module the moment `v1` moves.
Module callers are never re-baselined, and module `.github/` is locked. So keep interfaces
backward-compatible: add optional inputs with defaults, and keep job names and file names.
A second major tag belongs to the post-GA release model that will replace the single floating
`v1` described above. It isn't created ad hoc.

## License

This project is licensed under the Apache-2.0 License.

## Repository-Level Permissions

This repository enforces a default of `permissions: read-all` at the repository level. This ensures that any workflow job without an explicit `permissions` block defaults to read-only access, following the principle of least privilege.

**Setup (GitHub repo settings):**

1. Navigate to **Settings → Actions → General → Workflow permissions**
2. Select **"Read repository contents and packages permissions"**
3. Save

Individual reusable workflows declare only the elevated permissions they need (e.g., `contents: write` for publication, `id-token: write` for OIDC). All other jobs inherit the restrictive default.

## OIDC Trust Policy for Functional Tests

The functional tests workflow uses OIDC federation to assume an IAM role in the module author's test account. The IAM role's trust policy **must** pin the role to **one** module repo (`sub` and `repository`) and to the central repo's reusable workflow (`job_workflow_ref`), so no other repo and no other workflow can assume it.

A complete trust policy template is provided at [`docs/oidc-trust-policy.json`](docs/oidc-trust-policy.json).

> **On the ABP platform this is fully automated** — the `module-infra` Terraform
> root in abp-bootstrap creates this role (per module, hub→spoke) and writes its ARN
> to the `AWS_OIDC_ROLE_ARN` repo secret. The manual steps below are the reference
> for consuming these workflows **outside** ABP's bootstrap process.

**Manual setup (non-ABP consumers):**

1. Create an IAM OIDC identity provider for `token.actions.githubusercontent.com/<ENTERPRISE_SLUG>` in your test account (if not already present). For GitHub Enterprise orgs with a custom OIDC issuer, the provider URL includes the enterprise slug (e.g., `token.actions.githubusercontent.com/myenterprise`). For non-enterprise orgs, use `token.actions.githubusercontent.com` without a suffix.
2. Create an IAM role with the trust policy from `docs/oidc-trust-policy.json`.
3. Replace `<ACCOUNT_ID>` with your AWS account ID, `<ENTERPRISE_SLUG>` with your enterprise slug (or remove the suffix for non-enterprise orgs), `<ENTERPRISE_ID>`, `<ORG>` / `<ORG_ID>`, `<MODULE_REPO>` / `<REPO_ID>` with the numeric GitHub IDs (`gh api orgs/<ORG> --jq .id`, `gh api repos/<ORG>/<MODULE_REPO> --jq .id`), and `<CENTRAL_REPO>` with the central repo name. Create one role per module repo.
4. Attach the permissions policies needed for your module's functional tests (e.g., EC2, S3, IAM).
5. Store the role ARN as a GitHub Actions secret (`AWS_OIDC_ROLE_ARN`) in your module repo.

The `Condition` block ensures only the central repo's `tf-module-functional-tests.yml` workflow, running for that one module repo in its `functional-test` environment, can assume the role. Every condition is an exact match, with no wildcards. It matches what the platform's control plane creates for each module account:

```json
"StringEquals": {
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:aud": "sts.amazonaws.com",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:enterprise_id": "<ENTERPRISE_ID>",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:repository_owner_id": "<ORG_ID>",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:repository_id": "<REPO_ID>",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:repository": "<ORG>/<MODULE_REPO>",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:sub": [
    "repo:<ORG>/<MODULE_REPO>:environment:functional-test",
    "repo:<ORG>@<ORG_ID>/<MODULE_REPO>@<REPO_ID>:environment:functional-test"
  ],
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:environment": "functional-test",
  "token.actions.githubusercontent.com/<ENTERPRISE_SLUG>:job_workflow_ref": "<ORG>/<CENTRAL_REPO>/.github/workflows/tf-module-functional-tests.yml@refs/tags/v1"
}
```

- `sub` has two exact forms: the name-only form (repos created before 2026-07-15) and the immutable form with the numeric org and repo IDs (repos created or renamed after). `repository_id` and `repository_owner_id` pin the IDs separately, so the name-only form can't match a re-created repo with the same name.
- `enterprise_id` accepts only tokens from your GitHub enterprise.
- `job_workflow_ref` is pinned to the workflow file **and** the ref: `@refs/tags/v1`, the ref the callers use (`@v1`). A run of the central workflow from any other ref (a feature branch, an old SHA) gets no credentials. If you call the workflows at another ref, change both together (`local.central_ref` in the identity module).

### OIDC Trust Policy for AI Review

The AI workflows assume a **separate** IAM role (`<repo>-ai-review`), distinct from the functional-test role. Its trust policy lists the AI workflow refs — `tf-module-ai-review.yml` (PR review), `tf-module-ai-issue-triage.yml` (issue triage) and `tf-module-ai-tenet-review.yml` (tenet review, a Converse call, which IAM authorizes as `bedrock:InvokeModel`) — so one shared role serves all three (the Bedrock permission is identical). It grants only `bedrock:InvokeModel` / `bedrock:InvokeModelWithResponseStream` on the Claude inference profiles, **conditioned** on the approved Bedrock Guardrail being applied (`bedrock:GuardrailIdentifier`), plus `bedrock:ApplyGuardrail` on the guardrail. Both the role and the guardrail live in the module's own AWS account and are provisioned by abp-bootstrap's `module-infra` Terraform root (`modules/module-aws/identity`). Its trust-policy template is [`docs/oidc-trust-policy-ai-review.json`](docs/oidc-trust-policy-ai-review.json): the same exact per-repo conditions, with the three AI workflow refs in `job_workflow_ref`, and the repo's default branch instead of the environment: `sub` = `repo:<ORG>/<MODULE_REPO>:ref:refs/heads/<DEFAULT_BRANCH>` (and the immutable form) and `ref` = `refs/heads/<DEFAULT_BRANCH>`. The AI workflows run on PR conversation comments, issue comments and new issues, all from the default branch; a diff-line comment's context (`pull_request`) isn't trusted.

## CODEOWNERS Requirements for Module Repos

Module repos must include a `CODEOWNERS` file that protects security-sensitive paths. A template is provided in the [`terraform-aws-template`](https://github.com/aws-ia/terraform-aws-template) repository.

**Required CODEOWNERS entries:**

```
.config/                @aws-ia/aws-ia-abp-v2-admin
.github/workflows/      @aws-ia/aws-ia-abp-v2-admin
```

This ensures that changes to suppression configs, helper scripts, and caller workflows require approval from the `@aws-ia/aws-ia-abp-v2-admin` team.

**Branch protection requirement:**

Module repos must enable the following branch protection rule on `main`:

1. Navigate to **Settings → Branches → Branch protection rules** for `main`
2. Enable **"Require review from Code Owners"**
3. Save

This ensures that PRs modifying CODEOWNERS-protected paths cannot be merged without the required team approval, even if the PR has other approvals.
