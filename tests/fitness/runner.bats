#!/usr/bin/env bats
# fitness/run.sh: the runner. Summary table, exit codes, and a check that can't be skipped.

load helpers

@test "RUN-01: a clean repo passes, and the summary table lists every check with its tenet" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/review-allowed.yml.fixture tf-module-ai-review.yml
  export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  run bash "$FITNESS_DIR/run.sh" "$r"
  [ "$status" -eq 0 ]
  grep -qF '| Tenet | Check | Result | Findings |' "$GITHUB_STEP_SUMMARY"
  for check in "$FITNESS_DIR"/checks/*.sh; do
    id=$(basename "$check" .sh)
    grep -qE "^\| F[0-9]+ \| \`$id\` \| ✅ pass" "$GITHUB_STEP_SUMMARY"
  done
}

@test "RUN-02: one failing check fails the run and shows ❌ with its finding count" {
  r=$(new_repo)
  add_workflow "$r" ai-read-only/job-contents-write.yml.fixture tf-module-ai-review.yml
  export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  run bash "$FITNESS_DIR/run.sh" "$r"
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error file=.github/workflows/tf-module-ai-review.yml"* ]]
  cat "$GITHUB_STEP_SUMMARY"
  grep -qE '^\| F5 \| `ai-read-only` \| ❌ fail \| 1 finding' "$GITHUB_STEP_SUMMARY"
}

@test "RUN-03: every check declares a tenet" {
  for check in "$FITNESS_DIR"/checks/*.sh; do
    grep -qE '^# tenet: [A-Z][A-Z0-9]*$' "$check" || { echo "no tenet header: $check"; return 1; }
  done
}

@test "RUN-04: today's repo passes the whole run" {
  run bash "$FITNESS_DIR/run.sh" "$REPO_ROOT"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "RUN-05: a root that doesn't exist fails" {
  run bash "$FITNESS_DIR/run.sh" "$BATS_TEST_TMPDIR/does-not-exist"
  [ "$status" -ne 0 ]
  [[ "$output" == *"is not a directory"* ]]
}
