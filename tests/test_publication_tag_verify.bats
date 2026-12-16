#!/usr/bin/env bats
# test_publication_tag_verify.bats — tf-module-publication.yml signs nothing unless the release
# tag points at the validated commit (a tag must not publish a commit that wasn't validated).
#
# The "Verify the tag points at the validated commit" step is extracted with yq and run with a
# stubbed gh. A wiring check confirms it sits before the tarball download with the same
# condition, so a failure stops the download and the attestation.
#
# Run: bats tests/test_publication_tag_verify.bats   (needs yq v4 and jq)

WF="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/.github/workflows/tf-module-publication.yml"
SEL='.jobs.publish.steps[] | select(.id == "verify-tag")'
VALID=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
TAGOBJ=3333333333333333333333333333333333333333

setup() {
  STEP="${BATS_TEST_TMPDIR}/verify.sh"
  yq "$SEL | .run" "$WF" >"$STEP"
  [ -s "$STEP" ]
  STUB="${BATS_TEST_TMPDIR}/api"
  mkdir -p "$STUB" "${BATS_TEST_TMPDIR}/bin"
  # gh api <endpoint> [--jq EXPR]
  cat >"${BATS_TEST_TMPDIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
f="$STUB/$(printf '%s' "$2" | tr '/' '_')"
[ -f "$f" ] || exit 1
if [ "${3:-}" = "--jq" ]; then jq -r "$4" "$f"; else cat "$f"; fi
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
  export PATH="${BATS_TEST_TMPDIR}/bin:$PATH" STUB
  export GITHUB_REPOSITORY=acme/terraform-aws-foo VERSION=v1.2.0 GITHUB_SHA="$VALID"
}

ref() { echo "{\"object\": {\"type\": \"$1\", \"sha\": \"$2\"}}" >"$STUB/repos_acme_terraform-aws-foo_git_ref_tags_v1.2.0"; }
tagobj() { echo "{\"object\": {\"type\": \"commit\", \"sha\": \"$1\"}}" >"$STUB/repos_acme_terraform-aws-foo_git_tags_${TAGOBJ}"; }

@test "TC-PUBTAG-01: a lightweight tag at the validated commit passes" {
  ref commit "$VALID"
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"points at the validated commit"* ]]
}

@test "TC-PUBTAG-02: a tag at another commit is refused" {
  ref commit "$OTHER"
  run bash "$STEP"
  [ "$status" -eq 1 ]
  [[ "$output" == *"points at ${OTHER}, not the validated commit ${VALID}"* ]]
}

@test "TC-PUBTAG-03: an annotated tag is dereferenced (pass and refuse)" {
  ref tag "$TAGOBJ"
  tagobj "$VALID"
  run bash "$STEP"
  [ "$status" -eq 0 ]
  tagobj "$OTHER"
  run bash "$STEP"
  [ "$status" -eq 1 ]
}

@test "TC-PUBTAG-04: an unreadable tag or tag object fails closed" {
  run bash "$STEP"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Can't read tag v1.2.0"* ]]
  ref tag "$TAGOBJ"
  run bash "$STEP"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Can't dereference annotated tag"* ]]
}

@test "TC-PUBTAG-05: wiring: the check runs before the download, under the same condition" {
  names=$(yq '[.jobs.publish.steps[].name] | to_entries | .[] | .key + ":" + .value' "$WF")
  v=$(printf '%s\n' "$names" | sed -n 's/^\([0-9]*\):Verify the tag points at the validated commit$/\1/p')
  d=$(printf '%s\n' "$names" | sed -n 's/^\([0-9]*\):Download release tarball for attestation$/\1/p')
  [ -n "$v" ] && [ -n "$d" ] && [ "$v" -lt "$d" ]
  [ "$(yq "$SEL | .if" "$WF")" = "$(yq '.jobs.publish.steps[] | select(.id == "download-archive") | .if' "$WF")" ]
  # Neither step may opt out of the implicit success() (a failed check must stop the download).
  run grep -E 'always\(\)|failure\(\)|cancelled\(\)' <<<"$(yq '.jobs.publish.steps[] | select(.id == "download-archive") | .if' "$WF")"
  [ "$status" -ne 0 ]
  [ "$(yq "$SEL | .env.GH_TOKEN" "$WF")" = '${{ github.token }}' ]
}
