# Security Tests — abp-central

These tests validate the security controls implemented in `.github/scripts/`.
They are evidence for the security review and should be re-run
any time the corresponding script is modified.

## Prerequisites

```bash
brew install bats-core   # macOS
# or
apt-get install bats     # Linux
```

## Running the Tests

Run all tests:
```bash
$(brew --prefix bats-core)/bin/bats tests/
```

Run a specific test file:
```bash
$(brew --prefix bats-core)/bin/bats tests/test_auth_check.bats
```

## Test Coverage

| Test File | Script Under Test | What It Validates | Trust Boundary |
|-----------|-------------------|-------------------|----------------|
| `test_auth_check.bats` | `actions/auth-check/auth-check.sh` | Authorization gate — bot actors always rejected, trusted vs untrusted actor, fast path, API fallback, fail-closed | Boundary A |
| `test_destroy_protection.bats` | `.github/scripts/destroy-protection-check.sh` | Destroy protection gate — blocks apply without `allow_destroy=true` property | Boundary A |
| `test_repo_check.bats` | `actions/repo-check/repo-check.sh` | Repo property gate — module name and org, `tier=protected`, org-sourced module rules in force on main, branch creation locked, release-tag lock (publication); fail-closed on any API error | Boundary A |
| `test_ai_context.bats` | `actions/ai-context/build-context.sh` | AI prompt builder — 128-bit nonce per run; fake and real closing tags can't end a section; hidden content stripped (text) or made visible (diff); `::` workflow commands broken; trusted-author and trigger-time filters; recorded API calls; fail-closed fetches; diff without ext-diff/textconv drivers; size caps | AI input |
| `test_ai_clean_comment.bats` | `actions/ai-comment/clean-comment.sh` | AI output cleaning — @mentions neutralised, secret-shaped strings redacted (gitleaks subset), length cap; ordinary review text unchanged; idempotent | AI output |
| `test_ai_comment.bats` | `actions/ai-comment/ai-comment.sh` | AI comment posting — withheld on a tool-check failure, fixed notice on a failed run, cleaned text otherwise; header never @-mentions; exactly one POST | AI output |
| `test_ai_tool_allowlist.bats` | `.github/workflows/tf-module-ai-{review,issue-triage}.yml`, `actions/ai-comment/check-tools.sh` | AI tool allowlist and least privilege (static, via yq, each assertion also shown to fail on a mutated copy) and the run-time tool check (fail closed) | AI tools |

### Fitness checks (`tests/fitness/`)

The fitness checks enforce the settled framework tenets. Unlike the security tests above, CI
**does** run these: the `fitness` job runs `bats tests/fitness` before `fitness/run.sh .`. Each
check has planted-defect fixtures (`tests/fitness/fixtures/<check>/*.fixture`, stored with a
`.fixture` suffix so actionlint/zizmor/Checkov don't scan them) that it must fail on.

| Test file | Check | Tenet |
|-----------|-------|-------|
| `tests/fitness/ai-read-only.bats` | `fitness/checks/ai-read-only.sh` | F5 |
| `tests/fitness/app-token-scope.bats` | `fitness/checks/app-token-scope.sh` (identical copy in abp-bootstrap) | F2 |
| `tests/fitness/zizmor-overlap.bats` | zizmor `github-app` still fails the org-wide fixture | F2 |
| `tests/fitness/runner.bats` | `fitness/run.sh` (summary table, exit codes, tenet headers) | — |

## Script → Test Mapping

| If you modify... | Re-run... |
|-----------------|-----------|
| `actions/auth-check/auth-check.sh` | `test_auth_check.bats` (14 tests) |
| `.github/scripts/destroy-protection-check.sh` | `test_destroy_protection.bats` (4 tests) |
| `actions/repo-check/repo-check.sh` | `test_repo_check.bats` (43 tests) |
| `actions/ai-context/build-context.sh` | `test_ai_context.bats` (28 tests) |
| `actions/ai-comment/clean-comment.sh` | `test_ai_clean_comment.bats` (18 tests) |
| `actions/ai-comment/ai-comment.sh`, `check-tools.sh` | `test_ai_comment.bats` (10 tests), `test_ai_tool_allowlist.bats` (39 tests) |
| `.github/workflows/tf-module-ai-*.yml` | `test_ai_tool_allowlist.bats` (39 tests) |
| `.github/workflows/tf-module-publication.yml` | `test_publication_tag_verify.bats` (5 tests), `test_publication_placeholder.bats` (6 tests) |

The AI tests need `jq`, `yq` (v4), `perl` and `git`. They work with macOS's bash 3.2. A
"must not" check is written `none cmd` or `if cmd; then return 1; fi`, never `! cmd`, and a
`[[ ]]` check ends in `|| false`: bats doesn't fail a test on a `!`-negated command, nor (under
bash 3.2) on a failing `[[ ]]` mid-test.

## Expected Output

All 18 tests should pass:

```
1..18
ok 1 TC-AUTH-01: OWNER association is authorized (fast path)
ok 2 TC-AUTH-02: MEMBER association is authorized (fast path)
ok 3 TC-AUTH-03: COLLABORATOR association is authorized (fast path)
ok 4 TC-AUTH-04: CONTRIBUTOR with read permission is rejected
ok 5 TC-AUTH-05: NONE association with no API permission is rejected
ok 6 TC-AUTH-06: CONTRIBUTOR with empty API response is rejected (fail-closed)
ok 7 TC-AUTH-07: CONTRIBUTOR with write permission is authorized (fallback path)
ok 8 TC-AUTH-08: CONTRIBUTOR with admin permission is authorized (fallback path)
ok 9 TC-AUTH-09: workflow_dispatch skips authorization check entirely
ok 10 TC-AUTH-10: bot actor with MEMBER association is rejected
ok 11 TC-AUTH-11: bot actor with OWNER association is rejected
ok 12 TC-AUTH-12: bot actor is rejected even if the permission API would return write
ok 13 TC-AUTH-13: bot actor is rejected even if the permission API would return admin
ok 14 TC-AUTH-14: human login containing 'bot' (no [bot] suffix) still passes
ok 15 TC-DATA-01: plan with no destroy actions passes without checking property
ok 16 TC-DATA-02: destroy with allow_destroy=true is permitted
ok 17 TC-DATA-03: destroy without allow_destroy property is blocked
ok 18 TC-DATA-04: missing plan JSON file exits with error

18 tests, 0 failures
```

## Adding New Tests

1. Add the test case to the appropriate `.bats` file
2. Add a row to the security test-case table in the platform docs
3. Update the expected output above
