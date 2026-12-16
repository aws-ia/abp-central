#!/usr/bin/env bats
# fitness/checks/app-token-scope.sh: framework tenet F2 (App tokens are scoped).
# Identical in abp-central (tests/fitness/) and abp-bootstrap (scripts/tests/fitness/).

load helpers

@test "ATS-01: scoped, current-repo and reasoned org-wide tokens pass" {
  r=$(new_repo)
  add_workflow "$r" app-token-scope/cases.yml.fixture cases.yml
  run_check app-token-scope "$r"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ATS-02: org-wide without ignore, no permission-*, and ignore without reason all fail" {
  r=$(new_repo)
  add_workflow "$r" app-token-scope/bad.yml.fixture bad.yml
  f="$r/.github/workflows/bad.yml"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  assert_finding F2 app-token-scope .github/workflows/bad.yml "$(line_of "$f" 'FAIL org-wide, no ignore')"
  assert_finding F2 app-token-scope .github/workflows/bad.yml "$(line_of "$f" 'FAIL repo-scoped but no permission')"
  assert_finding F2 app-token-scope .github/workflows/bad.yml "$(line_of "$f" 'FAIL org-wide, ignore without a reason')"
  assert_finding F2 app-token-scope .github/workflows/bad.yml "$(line_of "$f" 'FAIL owner with an empty repositories list')"
  [ "$(grep -c '^::error' <<<"$output")" -eq 4 ]
  [[ "$output" == *"no written reason"* ]]
}

@test "ATS-06: review probe: mixed-case action names are still App tokens" {
  r=$(new_repo)
  sed 's|actions/create-github-app-token@|Actions/Create-GitHub-App-Token@|' \
    "$FIXTURES/app-token-scope/bad.yml.fixture" > "$r/.github/workflows/bad.yml"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  [ "$(grep -c '^::error' <<<"$output")" -eq 4 ]
}

@test "ATS-07: review probe: an org-wide token behind a YAML anchor fails" {
  r=$(new_repo)
  {
    printf 'name: anchors\non: workflow_dispatch\npermissions: {}\n'
    printf 'x-with: &w\n  app-id: x\n  private-key: y\n  owner: some-org\n  permission-contents: read\n'
    printf 'jobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n'
    printf '      - name: FAIL anchored org-wide token\n        uses: actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349 # v2.2.2\n        with: *w\n'
  } > "$r/.github/workflows/anchors.yml"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"owner: makes it org-wide"* ]]
}

@test "ATS-08: a root with no workflow or action files fails (nothing to verify)" {
  r="$BATS_TEST_TMPDIR/empty"
  mkdir -p "$r"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nothing to verify"* ]]
}

@test "ATS-03: an org-wide token inside a composite action fails" {
  r=$(new_repo)
  mkdir -p "$r/actions/mint"
  cp "$FIXTURES/app-token-scope/action.yml.fixture" "$r/actions/mint/action.yml"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  assert_finding F2 app-token-scope actions/mint/action.yml 6
}

@test "ATS-04: planted defect in a real workflow: drop the reason above an org-wide token" {
  real=$(grep -l 'ignore\[github-app\]' "$REPO_ROOT"/.github/workflows/*.yml 2>/dev/null | head -n 1 || true)
  [ -n "$real" ] || skip "this repo has no org-wide App token"
  r=$(new_repo)
  name=$(basename "$real")
  # Delete every comment-only line: that removes the reason block above each step.
  grep -vE '^[[:space:]]*#' "$real" > "$r/.github/workflows/$name"
  run_check app-token-scope "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no written reason"* ]]
}

@test "ATS-05: today's repo passes" {
  run_check app-token-scope "$REPO_ROOT"
  echo "$output"
  [ "$status" -eq 0 ]
}
