#!/usr/bin/env bats
# fitness/checks/ai-read-only.sh: framework tenet F5 (Claude is read-only).
# Each failing fixture is a planted defect: the check must fail on it, citing tenet + line.

load helpers

@test "AIRO-01: allowed scopes pass (review may write pull-requests; non-AI jobs out of scope)" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/review-allowed.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "AIRO-02: the same workflow under a name the allowlist doesn't know fails" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/review-allowed.yml.fixture other-ai.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  assert_finding F5 ai-read-only .github/workflows/other-ai.yml 7
  assert_finding F5 ai-read-only .github/workflows/other-ai.yml 19
}

@test "AIRO-03: job-level contents: write fails, even with an allowlisted file name" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/job-contents-write.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-review.yml 11
  [[ "$output" == *"contents: write"* ]]
}

@test "AIRO-04: App token with permission-contents: write fails" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/token-contents-write.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-review.yml 17
}

@test "AIRO-05: permissions: write-all fails" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/write-all.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-review.yml 4
}

@test "AIRO-06: no explicit permissions, and an App token without permission-*, both fail" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/no-permissions.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no explicit permissions"* ]]
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-review.yml 8
}

@test "AIRO-07: an unparseable workflow fails closed" {
  r=$(new_repo)
  printf 'jobs: [unclosed\n' > "$r/.github/workflows/broken.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  assert_finding F5 ai-read-only .github/workflows/broken.yml 1
}

@test "AIRO-09: planted defect in the real review workflow (token contents read -> write) fails" {
  r=$(new_repo)
  sed 's/permission-contents: read/permission-contents: write/' \
    "$REPO_ROOT/.github/workflows/tf-module-ai-review.yml" > "$r/.github/workflows/tf-module-ai-review.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  line=$(grep -n 'permission-contents: write' "$r/.github/workflows/tf-module-ai-review.yml" | cut -d: -f1)
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-review.yml "$line"
}

@test "AIRO-10: planted defect in the real triage workflow (issues: write moved to review's name) fails" {
  r=$(new_repo)
  cp "$REPO_ROOT/.github/workflows/tf-module-ai-issue-triage.yml" "$r/.github/workflows/tf-module-ai-review.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"issues: write"* ]]
}

@test "AIRO-11: review probes: sub-action and mixed-case action names are still AI jobs / App tokens" {
  real="$REPO_ROOT/.github/workflows/tf-module-ai-review.yml"
  r=$(new_repo)
  sed -e 's|anthropics/claude-code-action@|Anthropics/Claude-Code-Action/base-action@|' \
      -e 's|actions/create-github-app-token@|Actions/Create-GitHub-App-Token@|' \
      -e 's/permission-contents: read/permission-contents: write/' \
      "$real" > "$r/.github/workflows/tf-module-ai-review.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"App token in AI job ai-review grants contents: write"* ]]
}

@test "AIRO-12: review probe: write permissions behind a YAML anchor fail" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/anchors.yml.fixture tf-module-ai-review.yml
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"job claude grants contents: write"* ]]
}

@test "AIRO-13: review probe: an expression-valued App token permission fails" {
  r=$(new_repo)
  sed 's/permission-contents: read/permission-contents: ${{ inputs.level }}/' \
    "$REPO_ROOT/.github/workflows/tf-module-ai-review.yml" > "$r/.github/workflows/tf-module-ai-review.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *'grants contents: ${{ inputs.level }}'* ]]
}

@test "AIRO-15: planted defect in the real tenet-review workflow (token contents read -> write) fails" {
  # The tenet reviewer calls Bedrock Converse from an ABP AI action, not claude-code-action;
  # its jobs are AI jobs all the same (F5 covers them explicitly).
  r=$(new_repo)
  sed 's/permission-contents: read/permission-contents: write/' \
    "$REPO_ROOT/.github/workflows/tf-module-ai-tenet-review.yml" > "$r/.github/workflows/tf-module-ai-tenet-review.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  line=$(grep -n 'permission-contents: write' "$r/.github/workflows/tf-module-ai-tenet-review.yml" | cut -d: -f1)
  assert_finding F5 ai-read-only .github/workflows/tf-module-ai-tenet-review.yml "$line"
}

@test "AIRO-16: the tenet-review workflow under a name the allowlist doesn't know fails (both jobs)" {
  r=$(new_repo)
  cp "$REPO_ROOT/.github/workflows/tf-module-ai-tenet-review.yml" "$r/.github/workflows/other-ai.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  grep -q 'App token in AI job review grants issues: write' <<<"$output"
  grep -q 'App token in AI job override grants pull-requests: write' <<<"$output"
}

@test "AIRO-17: an ABP AI action at any ref or sub-path marks an AI job; other central actions don't" {
  r=$(new_repo)
  printf '%s\n' 'on: workflow_call' 'permissions: {}' 'jobs:' '  a:' '    runs-on: ubuntu-latest' \
    '    permissions:' '      contents: write' '    steps:' '      - uses: aws-ia/abp-central/actions/ai-comment@main' \
    '  b:' '    runs-on: ubuntu-latest' '    permissions:' '      contents: write' '    steps:' \
    '      - uses: aws-ia/abp-central/actions/repo-check@v1' > "$r/.github/workflows/x.yml"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  grep -q 'job a grants contents: write' <<<"$output"
  none_out=$(grep -c 'job b grants' <<<"$output" || true)
  [ "$none_out" -eq 0 ]
}

@test "AIRO-08: today's abp-central workflows pass" {
  run_check ai-read-only "$REPO_ROOT"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "AIRO-14: a root with no workflow files fails (nothing to verify)" {
  r="$BATS_TEST_TMPDIR/empty"
  mkdir -p "$r"
  run_check ai-read-only "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nothing to verify"* ]]
}
