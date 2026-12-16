# Changelog

All notable changes to `abp-central` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Module repos call these workflows at the major tag (`@v1`).

## [Unreleased]

## [1.0.0]

First release.

### Module workflows

- `tf-module-static-tests.yml`: static analysis of a Terraform module (Checkov, tflint, markdown
  lint, terraform-docs, ASH), with central default configs and a check that flags weakened
  security suppressions in a PR.
- `tf-module-functional-tests.yml`: functional tests in the module's AWS account, through GitHub
  OIDC. It runs only in the `functional-test` environment, after a second person approves.
- `tf-module-publication.yml`: creates a release from `VERSION` and `CHANGELOG.md`, and pushes the
  release tag with the repo's release deploy key.

### AI assist (read-only, Claude on Amazon Bedrock)

- `tf-module-ai-review.yml`: an advisory review of a pull request, on request from a trusted
  author. Fork PRs aren't reviewed.
- `tf-module-ai-issue-triage.yml`: advisory triage of an issue.
- `tf-module-ai-tenet-review.yml`: checks a request against the module's `TENETS.md` and posts a
  validated verdict and a `vision:*` label. One model call with no tools; `/vision-override` for
  maintainers.
- Claude only reads (`Read`, `Grep`, `Glob`) and never pushes. Untrusted input is wrapped before it
  reaches the prompt, a Bedrock Guardrail applies to every call, and one comment is posted by code
  after a tool check, `@mention` neutralising and secret redaction.

### Composite actions

- `repo-check`: the first step of every module job. It fails closed unless the calling repo is
  governed (`tier=protected`, module rulesets in force).
- `auth-check`, `ai-context`, `ai-comment`, `ai-tenet-review`: the AI workflows' trigger check,
  prompt building, comment posting and tenet reviewer.
- `config-resolver`, `suppression-diff`, `codeowners-check`: used by static tests.

### Release and governance

- `release-tag.yml`: the only way to create or move a release tag. An admin dispatches it, a second
  admin approves it in the `release` environment, and the release App moves the tag. Major tags
  (`v1`) move; exact versions (`v1.0.0`) are created once.
- Rulesets for this repo (`rulesets/`), fitness checks (`fitness/`), and OIDC trust policy templates
  (`docs/`).
- Workflows use least-privilege permissions, SHA-pinned actions, and no `${{ }}` expressions inside
  `run:` scripts.
