#!/usr/bin/env bats
# test_functional_tests_gate.bats — the functional-test approval lives in the central workflow
# (a caller can't be trusted to gate itself). Wiring checks on tf-module-functional-tests.yml. The
# template caller and the functional-test role's trust are checked where they live (the template
# and the platform's control plane). Run: bats tests (yq v4).

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
WF="$ROOT/.github/workflows/tf-module-functional-tests.yml"

step_index() { yq "[.jobs.functional-tests.steps[].name] | to_entries | map(select(.value == \"$1\")) | .[0].key // -1" "$WF"; }

@test "FTG-01: the central job runs in the functional-test environment" {
  [ "$(yq '.jobs.functional-tests.environment' "$WF")" = functional-test ]
}

@test "FTG-02: job permissions: id-token, contents read, statuses write, nothing else" {
  [ "$(yq '.jobs.functional-tests.permissions."id-token"' "$WF")" = write ]
  [ "$(yq '.jobs.functional-tests.permissions.contents' "$WF")" = read ]
  [ "$(yq '.jobs.functional-tests.permissions.statuses' "$WF")" = write ]
  [ "$(yq '.jobs.functional-tests.permissions | length' "$WF")" = 3 ]
}

@test "FTG-03: the authorization step refuses every trigger but pull_request and workflow_dispatch" {
  s='.jobs.functional-tests.steps[] | select(.name == "Authorization (approved in the functional-test environment)")'
  RUN="${BATS_TEST_TMPDIR}/auth.sh"
  yq "$s | .run" "$WF" >"$RUN"
  [ -s "$RUN" ]
  for e in pull_request workflow_dispatch; do
    run env GH_EVENT_NAME="$e" bash "$RUN"; [ "$status" -eq 0 ]
  done
  for e in issue_comment push pull_request_target workflow_run ""; do
    run env GH_EVENT_NAME="$e" bash "$RUN"; [ "$status" -eq 1 ]
  done
  # author_association no longer authorizes anything here.
  run grep -n "author_association" "$WF"
  [ "$status" -ne 0 ]
}

@test "FTG-04: the gate and the approval marker run before AWS credentials" {
  a=$(step_index "Authorization (approved in the functional-test environment)")
  m=$(step_index "Mark the approval on the PR")
  c=$(yq '[.jobs.functional-tests.steps[] | (.uses // "")] | to_entries | map(select(.value | test("configure-aws-credentials"))) | .[0].key // -1' "$WF")
  [ "$a" -ge 0 ] && [ "$m" -gt "$a" ] && [ "$c" -gt "$m" ]
}
