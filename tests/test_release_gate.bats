#!/usr/bin/env bats
# test_release_gate.bats — scripts/check-release-gate.sh and the release-tag.yml wiring
# (one admin must not be able to move a release tag alone). gh is stubbed: each test writes
# the API answers it wants into $STUB, keyed by endpoint (/ -> _).
# Run: bats tests/test_release_gate.bats   (needs yq v4 and jq)

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-release-gate.sh"
WF="$ROOT/.github/workflows/release-tag.yml"
MAIN=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222
BRANCH=3333333333333333333333333333333333333333
TAGOBJ=4444444444444444444444444444444444444444

setup() {
  STUB="${BATS_TEST_TMPDIR}/api"
  mkdir -p "$STUB" "${BATS_TEST_TMPDIR}/bin"
  cat >"${BATS_TEST_TMPDIR}/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
f="$STUB/$(printf '%s' "$2" | tr '/' '_')"
[ -f "$f" ] || exit 1
if [ "${3:-}" = "--jq" ]; then jq -r "$4" "$f"; else cat "$f"; fi
STUBEOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
  export PATH="${BATS_TEST_TMPDIR}/bin:$PATH" STUB
  export REPO=acme/abp-central ACTOR=alice TRIGGERING_ACTOR=alice ENVIRONMENT=release \
    ADMIN_TEAM=acme-admin TAG=v1 TARGET=""
  export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out"
  : >"$GITHUB_OUTPUT"
  role alice admin
  env_rule true Team acme-admin '{"protected_branches": false, "custom_branch_policies": true}'
  echo '{"branch_policies": [{"name": "main", "type": "branch"}]}' >"$STUB/repos_acme_abp-central_environments_release_deployment-branch-policies"
  echo "{\"sha\": \"$MAIN\"}" >"$STUB/repos_acme_abp-central_commits_main"
  compare "$MAIN" identical
  compare "$OLD" ahead
  compare "$BRANCH" diverged
  tags v1 "[{\"ref\": \"refs/tags/v1\", \"object\": {\"type\": \"commit\", \"sha\": \"$OLD\"}}]"
}

role() { echo "{\"role_name\": \"$2\"}" >"$STUB/repos_acme_abp-central_collaborators_$1_permission"; }
env_rule() { # $1 prevent_self_review, $2 reviewer type, $3 slug, $4 branch policy JSON
  echo "{\"protection_rules\": [{\"type\": \"required_reviewers\", \"prevent_self_review\": $1,
    \"reviewers\": [{\"type\": \"$2\", \"reviewer\": {\"slug\": \"$3\"}}]}],
    \"deployment_branch_policy\": $4}" >"$STUB/repos_acme_abp-central_environments_release"
}
compare() { echo "{\"status\": \"$2\"}" >"$STUB/repos_acme_abp-central_compare_$1...main"; }
tags() { echo "$2" >"$STUB/repos_acme_abp-central_git_matching-refs_tags_$1"; }
out() { grep "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-; }

@test "REL-01: moving v1 to main's head passes and reports move, sha and old sha" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out kind)" = major ]
  [ "$(out action)" = move ]
  [ "$(out sha)" = "$MAIN" ]
  [ "$(out old_sha)" = "$OLD" ]
}

@test "REL-02: a rollback to an older main commit passes" {
  export TARGET="$OLD"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out sha)" = "$OLD" ]
}

@test "REL-03: a commit that isn't on main fails" {
  export TARGET="$BRANCH"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not on main (compare status 'diverged')"* ]]
}

@test "REL-04: an unknown commit (compare fails) fails closed" {
  export TARGET=5555555555555555555555555555555555555555
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"can't compare"* ]]
}

@test "REL-05: a target that isn't a full SHA (a branch name, a short SHA) fails" {
  for t in main 1111111 refs/heads/main; do
    export TARGET="$t"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"must be a full 40-character commit SHA"* ]]
  done
}

@test "REL-06: a new major tag (v2) is created" {
  export TAG=v2
  tags v2 '[]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out action)" = create ]
}

@test "REL-07: a new exact version is created; an existing one is refused" {
  export TAG=v1.4.0
  tags v1.4.0 '[]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out kind)" = version ]
  [ "$(out action)" = create ]
  tags v1.4.0 "[{\"ref\": \"refs/tags/v1.4.0\", \"object\": {\"type\": \"commit\", \"sha\": \"$OLD\"}}]"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists; exact versions are created once"* ]]
}

@test "REL-08: matching-refs is a prefix match: v1 doesn't match v10 or v1.4.0" {
  tags v1 "[{\"ref\": \"refs/tags/v1.4.0\", \"object\": {\"type\": \"commit\", \"sha\": \"$OLD\"}},
            {\"ref\": \"refs/tags/v10\", \"object\": {\"type\": \"commit\", \"sha\": \"$OLD\"}}]"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out action)" = create ]
}

@test "REL-09: an annotated major tag is dereferenced for the old sha" {
  tags v1 "[{\"ref\": \"refs/tags/v1\", \"object\": {\"type\": \"tag\", \"sha\": \"$TAGOBJ\"}}]"
  echo "{\"object\": {\"sha\": \"$OLD\"}}" >"$STUB/repos_acme_abp-central_git_tags_$TAGOBJ"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out old_sha)" = "$OLD" ]
}

@test "REL-10: other tag names are refused (latest, v1.4, 1.4.0, v1-rc)" {
  for t in latest v1.4 1.4.0 v1-rc; do
    export TAG="$t"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"neither a major tag"* ]]
  done
}

@test "REL-11: an unreadable tag state fails closed" {
  rm "$STUB/repos_acme_abp-central_git_matching-refs_tags_v1"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"can't read the current state of tag 'v1'"* ]]
}

@test "REL-12: a non-admin dispatcher or re-runner fails" {
  role alice write
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"actor 'alice' has role 'write'"* ]]
  role alice admin
  export TRIGGERING_ACTOR=mallory
  role mallory maintain
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"triggering actor 'mallory' has role 'maintain'"* ]]
}

@test "REL-13: an unprotected or missing environment fails closed" {
  echo '{"protection_rules": [], "deployment_branch_policy": null}' >"$STUB/repos_acme_abp-central_environments_release"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no required-reviewers rule"* ]]
  rm "$STUB/repos_acme_abp-central_environments_release"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"environment 'release' can't be read"* ]]
}

@test "REL-14: self-review allowed, a wrong reviewer, or a branch policy beyond main fails" {
  env_rule false Team acme-admin '{"protected_branches": true, "custom_branch_policies": false}'
  run "$SCRIPT"; [ "$status" -eq 1 ]; [[ "$output" == *"self-review is not blocked"* ]]
  env_rule true Team acme-contrib '{"protected_branches": true, "custom_branch_policies": false}'
  run "$SCRIPT"; [ "$status" -eq 1 ]; [[ "$output" == *"is not a required reviewer"* ]]
  env_rule true Team acme-admin '{"protected_branches": false, "custom_branch_policies": true}'
  echo '{"branch_policies": [{"name": "*", "type": "branch"}]}' >"$STUB/repos_acme_abp-central_environments_release_deployment-branch-policies"
  run "$SCRIPT"; [ "$status" -eq 1 ]; [[ "$output" == *"must allow branch main only"* ]]
}

@test "REL-15: nothing is written to GITHUB_OUTPUT when the gate fails" {
  export TARGET="$BRANCH"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "REL-16: wiring: one job in the release environment; gate before any credential; scoped mint" {
  [ "$(yq '.jobs | keys | length' "$WF")" = 1 ]
  [ "$(yq '.jobs.release.environment' "$WF")" = release ]
  [ "$(yq '.permissions | length' "$WF")" = 0 ]
  [ "$(yq '.jobs.release.permissions."id-token"' "$WF")" = write ]
  [ "$(yq '.on | keys | .[]' "$WF")" = workflow_dispatch ]
  steps=$(yq '.jobs.release.steps[].name' "$WF")
  g=$(grep -n '^Check actor, approval, tag and target$' <<<"$steps" | cut -d: -f1)
  a=$(grep -n '^Configure AWS credentials' <<<"$steps" | cut -d: -f1)
  m=$(grep -n '^Mint release App token' <<<"$steps" | cut -d: -f1)
  [ -n "$g" ] && [ -n "$a" ] && [ -n "$m" ]
  [ "$g" -lt "$a" ] && [ "$a" -lt "$m" ]
  [ "$(yq '.jobs.release.steps[] | select(.id == "gate") | .run' "$WF")" = ./scripts/check-release-gate.sh ]
  [ "$(yq '.jobs.release.steps[] | select(.id == "gate") | .env.ENVIRONMENT' "$WF")" = release ]
  mint='.jobs.release.steps[] | select(.id == "app-token") | .with'
  [ "$(yq "$mint | .repositories" "$WF")" = '${{ github.event.repository.name }}' ]
  [ "$(yq "$mint | .permission-contents" "$WF")" = write ]
  [ "$(yq "$mint | keys | map(select(test(\"^permission-\"))) | length" "$WF")" = 1 ]
}

@test "REL-17: the move is one atomic ref update, never a delete" {
  run grep -nE 'X DELETE|:refs/tags|git push' "$WF"
  [ "$status" -ne 0 ]
  grep -q -- '-X PATCH "repos/${REPO}/git/refs/tags/${TAG}"' "$WF"
}

@test "REL-18: the old retag script is gone" {
  [ ! -e "$ROOT/scripts/retag.sh" ]
}
