#!/usr/bin/env bats
# test_publication_placeholder.bats — tf-module-publication.yml treats VERSION v0.0.0 (the
# template placeholder) as "not released yet": a notice, the release checks and the publish job
# skipped, the run green. Every other version runs every check as before.
#
# The "Detect template placeholder version" step is extracted with yq and run; wiring checks
# confirm the release checks and the publish job depend on its output, and fail closed.
#
# Run: bats tests/test_publication_placeholder.bats   (needs yq v4)

WF="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/.github/workflows/tf-module-publication.yml"
SEL='.jobs.validate.steps[] | select(.id == "placeholder")'

setup() {
  STEP="${BATS_TEST_TMPDIR}/placeholder.sh"
  yq "$SEL | .run" "$WF" >"$STEP"
  [ -s "$STEP" ]
  export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output"
  : >"$GITHUB_OUTPUT"
}

@test "TC-PUBPH-01: v0.0.0 is the placeholder, with a notice" {
  VERSION=v0.0.0 run bash "$STEP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"::notice::VERSION is the template placeholder v0.0.0, nothing to publish"* ]] || false
  grep -qx 'placeholder=true' "$GITHUB_OUTPUT"
}

@test "TC-PUBPH-02: any other version is not the placeholder" {
  for v in v0.0.1 v1.0.0 v0.1.0 v10.0.0; do
    : >"$GITHUB_OUTPUT"
    VERSION="$v" run bash "$STEP"
    [ "$status" -eq 0 ]
    [ "$(cat "$GITHUB_OUTPUT")" = "placeholder=false" ]
  done
}

@test "TC-PUBPH-03: VERSION reaches the step through env, not \${{ }} in run" {
  [ "$(yq "$SEL | .env.VERSION" "$WF")" = '${{ steps.version.outputs.version }}' ]
  if grep -q '\${{' "$STEP"; then return 1; fi
}

@test "TC-PUBPH-04: wiring: the check runs right after VERSION validation" {
  names=$(yq '[.jobs.validate.steps[].id // ""] | to_entries | .[] | .key + ":" + .value' "$WF")
  v=$(printf '%s\n' "$names" | sed -n 's/^\([0-9]*\):version$/\1/p')
  p=$(printf '%s\n' "$names" | sed -n 's/^\([0-9]*\):placeholder$/\1/p')
  [ -n "$v" ] && [ -n "$p" ] && [ "$p" -eq $((v + 1)) ]
  [ "$(yq '.jobs.validate.outputs.placeholder' "$WF")" = '${{ steps.placeholder.outputs.placeholder }}' ]
}

@test "TC-PUBPH-05: wiring: release checks are skipped only for the placeholder" {
  for n in "Check required files" "Check CHANGELOG entry" "Check version regression" "Check existing git tag"; do
    [ "$(yq ".jobs.validate.steps[] | select(.name == \"$n\") | .if" "$WF")" = "steps.placeholder.outputs.placeholder == 'false'" ]
  done
}

@test "TC-PUBPH-06: wiring: the publish job runs only when placeholder is 'false' (fails closed)" {
  [ "$(yq '.jobs.publish.if' "$WF")" = "needs.validate.outputs.placeholder == 'false'" ]
  [ "$(yq '.jobs.publish.environment' "$WF")" = "publication" ]
}
