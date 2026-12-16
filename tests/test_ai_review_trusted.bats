#!/usr/bin/env bats
# test_ai_review_trusted.bats — the "Resolve trusted comment authors" step of
# tf-module-ai-review.yml fails closed.
#
# The step's run: block is extracted from the workflow with yq and run with a stubbed gh.
# ai-context reads an EMPTY actors list as "include all", so the step must never emit one:
# on a listing failure, too many authors, or no trusted author it emits the triggering
# commenter plus Claude's bot; an author whose permission lookup fails is left out.
#
# Run: bats tests/test_ai_review_trusted.bats   (needs yq v4)

WF="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/.github/workflows/tf-module-ai-review.yml"

setup() {
  STEP="${BATS_TEST_TMPDIR}/trusted.sh"
  yq '.jobs[].steps[] | select(.id == "trusted") | .run' "$WF" >"$STEP"
  [ -s "$STEP" ]
  STUB="${BATS_TEST_TMPDIR}/api"
  mkdir -p "$STUB" "${BATS_TEST_TMPDIR}/bin"
  # gh api [--paginate] <endpoint> --jq EXPR: answer from $STUB/<endpoint with / and ? as _>
  # through jq; a missing file is an API error.
  cat >"${BATS_TEST_TMPDIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
shift
[ "$1" = "--paginate" ] && shift
f="$STUB/$(printf '%s' "$1" | tr '/?=&' '____')"
[ -f "$f" ] || exit 1
jq -r "$3" "$f"
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
  export PATH="${BATS_TEST_TMPDIR}/bin:$PATH" STUB
  export REPO=acme/terraform-aws-foo PR=7 CLAUDE_BOT="acme-claude[bot]" TRIGGER_ACTOR=alice
  export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out"
  : >"$GITHUB_OUTPUT"
  comments '[]'
  reviews '[]'
  review_comments '[]'
}

key() { printf '%s' "repos/acme/terraform-aws-foo/$1" | tr '/?=&' '____'; }
comments() { echo "$1" >"$STUB/$(key "issues/7/comments?per_page=100")"; }
reviews() { echo "$1" >"$STUB/$(key "pulls/7/reviews?per_page=100")"; }
review_comments() { echo "$1" >"$STUB/$(key "pulls/7/comments?per_page=100")"; }
perm() { echo "{\"permission\": \"$2\"}" >"$STUB/$(key "collaborators/$1/permission")"; }
user() { printf '{"user": {"login": "%s", "type": "%s"}}' "$1" "${2:-User}"; }
actors() { sed -n 's/^actors=//p' "$GITHUB_OUTPUT"; }

@test "TC-TRUST-01: trusted authors plus Claude's bot; read-level and bot authors are dropped" {
  comments "[$(user alice), $(user mallory), $(user dependabot Bot)]"
  reviews "[$(user bob)]"
  perm alice write
  perm bob admin
  perm mallory read
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "alice,bob,acme-claude[bot]" ]
}

@test "TC-TRUST-02: a failed comment listing fails closed (commenter + bot, never empty)" {
  rm "$STUB/$(key "pulls/7/comments?per_page=100")"
  perm alice write
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "alice,acme-claude[bot]" ]
  [[ "$output" == *"failing closed"* ]]
}

@test "TC-TRUST-03: more than 30 authors fails closed" {
  list=""
  for i in $(seq 1 31); do list="${list:+$list, }$(user "u$i")"; done
  comments "[$list]"
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "alice,acme-claude[bot]" ]
  [[ "$output" == *"31 comment authors"* ]]
}

@test "TC-TRUST-04: no trusted author resolved fails closed" {
  comments "[$(user mallory)]"
  perm mallory read
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "alice,acme-claude[bot]" ]
}

@test "TC-TRUST-05: an author whose permission lookup fails is left out" {
  comments "[$(user alice), $(user ghost)]"
  perm alice maintain
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "alice,acme-claude[bot]" ]
  [[ "$output" == *"Permission lookup failed for ghost"* ]]
}

@test "TC-TRUST-06: on workflow_dispatch (no commenter) the safe set is the bot only" {
  export TRIGGER_ACTOR=""
  rm "$STUB/$(key "issues/7/comments?per_page=100")"
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "acme-claude[bot]" ]
}

@test "TC-TRUST-07: a bot commenter is never added to the safe set" {
  export TRIGGER_ACTOR="other-app[bot]"
  comments "[$(user mallory)]"
  perm mallory none
  run bash "$STEP"
  [ "$status" -eq 0 ]
  [ "$(actors)" = "acme-claude[bot]" ]
}

@test "TC-TRUST-08: the step never writes an empty actors value" {
  run grep -nE 'actors=("|$)' "$STEP"
  [ "$status" -ne 0 ]
}
