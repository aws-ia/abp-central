#!/usr/bin/env bats
# test_tenet_override.bats: `/vision-override <reason>` is deterministic:
# admin or maintain role only (role_name, not permission), a fixed record comment, the
# vision:override label, and no model or AWS step.
#
# Run: bats tests/test_tenet_override.bats   (needs jq, perl, yq)

load tenet_helpers

setup() {
  tenet_setup
  W="$RUNNER_TEMP/abp-tenet-review"
  echo '{"permission":"admin","role_name":"admin"}' > "$FIX/perm-owner-a.json"
  echo '{"permission":"write","role_name":"maintain"}' > "$FIX/perm-maint-a.json"
  echo '{"permission":"write","role_name":"write"}' > "$FIX/perm-writer-a.json"
  echo '{"permission":"read","role_name":"triage"}' > "$FIX/perm-triager-a.json"
  echo '[{"name":"bug"},{"name":"vision:conflicts"}]' > "$FIX/labels.json"
}

# override ACTOR BODY: the override job's steps (override.sh, ai-comment, label).
override() {
  step override NUMBER=31 ACTOR="$1" COMMENT_BODY="$2" || return 1
  post_comment tenet-override notice NUMBER=31 BODY_FILE="$W/body.md" || return 1
  step label NUMBER=31 LABEL="$(get override label)"
}

@test "TC-TENET-O-01: a maintainer's override records actor, role, overridden verdict and reason; adds vision:override" {
  override maint-a "/vision-override The container image is a pilot-only experiment"
  body=$(posted)
  starts "$body" "### 🧭 ABP tenet review: override recorded · [run]("
  has "$body" $'- **Overridden by:** @​maint-a (maintain)'
  has "$body" '- **Verdict overridden:** `conflicts`'
  has "$body" "- **Reason:** The container image is a pilot-only experiment"
  has "$body" "no model was involved"
  [ "$(cat "$FIX/label-ops.log")" = "add vision:override" ]
}

@test "TC-TENET-O-02: an admin may override" {
  override owner-a "/vision-override ok by admin"
  has "$(posted)" "(admin)"
}

@test "TC-TENET-O-03: write, triage, unknown users and bots are refused: nothing posted, no label" {
  for a in writer-a triager-a stranger; do
    run step override NUMBER=31 ACTOR="$a" COMMENT_BODY="/vision-override please"
    [ "$status" -ne 0 ] || { echo "allowed: $a"; return 1; }
  done
  run step override NUMBER=31 ACTOR='claude-app[bot]' COMMENT_BODY="/vision-override please"
  [ "$status" -ne 0 ]
  [ ! -f "$FIX/posted-1.json" ]
  [ ! -s "$FIX/label-ops.log" ]
}

@test "TC-TENET-O-04: the role check reads role_name: a maintain user whose permission says write passes" {
  # (The API reports maintain as permission "write"; checking .permission would refuse them.)
  run step override NUMBER=31 ACTOR=maint-a COMMENT_BODY="/vision-override x"
  [ "$status" -eq 0 ]
  grep -q 'collaborators/maint-a/permission --jq .role_name' "$GH_CALLS"
}

@test "TC-TENET-O-05: no verdict label -> the record says none" {
  echo '[{"name":"bug"}]' > "$FIX/labels.json"
  override maint-a "/vision-override early call"
  has "$(posted)" '- **Verdict overridden:** `none`'
}

@test "TC-TENET-O-06: the reason is the first line only, control characters removed, capped at 500" {
  override maint-a "$(printf '/vision-override first line\x07 here\nsecond line @everyone')"
  body=$(posted)
  has "$body" "- **Reason:** first line here"
  lacks "$body" "second line"
  override maint-a "/vision-override $(printf 'r%.0s' $(seq 1 700))"
  reason=$(posted 2 | sed -n 's/^- \*\*Reason:\*\* //p')
  [ "${#reason}" -eq 500 ]
}

@test "TC-TENET-O-07: mentions and secret-shaped strings in the reason are cleaned" {
  override maint-a "/vision-override ask @aws-ia/admins, key AKIAABCDEFGHIJKLMNOP"
  body=$(posted)
  lacks "$body" "@aws-ia/admins"
  has "$body" "[redacted:aws-access-token]"
}

@test "TC-TENET-O-08: an empty reason is refused" {
  run step override NUMBER=31 ACTOR=maint-a COMMENT_BODY="/vision-override    "
  [ "$status" -ne 0 ]
}

@test "TC-TENET-O-09: an override leaves the verdict labels alone" {
  override maint-a "/vision-override x"
  none grep -q '^set' "$FIX/label-ops.log"
}

@test "TC-TENET-O-10: static: the override job has no id-token, no AWS step, no model step" {
  [ "$(yq -o=json '.jobs.override.permissions' "$TENET_WF" | jq -c .)" = '{"contents":"read"}' ]
  [ "$(yq '[.jobs.override.steps[] | select((.uses // "") | test("configure-aws-credentials|claude-code-action"))] | length' "$TENET_WF")" -eq 0 ]
  [ "$(yq '[.jobs.override.steps[] | select(.with.step == "call" or .with.step == "request")] | length' "$TENET_WF")" -eq 0 ]
  [ "$(yq '.jobs.override.steps[] | select(.id == "post") | .with.kind' "$TENET_WF")" = "tenet-override" ]
  none grep -q 'aws ' "$TR_DIR/override.sh"
}

@test "TC-TENET-O-11: a label step can only set one of the four vision labels" {
  run step label NUMBER=31 LABEL=bug
  [ "$status" -ne 0 ]
  run step label NUMBER=31 LABEL="vision:override,bug"
  [ "$status" -ne 0 ]
  [ ! -s "$FIX/label-ops.log" ]
}
