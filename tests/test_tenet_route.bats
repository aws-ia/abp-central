#!/usr/bin/env bats
# test_tenet_route.bats: the tenet reviewer's trigger and actor rules:
# route.sh on event fixtures, auth-check on route's outputs, and the workflow and
# caller wiring (static, yq).
#
# Run: bats tests/test_tenet_route.bats   (needs jq, yq)

load tenet_helpers

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
AUTH="${ROOT}/actions/auth-check/auth-check.sh"
# The caller template lives in the sibling terraform-aws-template repo; R-14 and R-15 skip without it.
CALLER="$(cd "$ROOT/.." && pwd)/terraform-aws-template/.github/workflows/claude-tenet-review.yml"

setup() { tenet_setup; }

# opened USER [TYPE] [ASSOC]: route an issues.opened event.
opened() {
  step route EVENT_NAME=issues EVENT_ACTION=opened ISSUE_NUMBER=7 IS_PR=false \
    ISSUE_USER="$1" ISSUE_USER_TYPE="${2:-User}" ISSUE_ASSOC="${3:-MEMBER}" ISSUE_CREATED_AT=2026-11-27T10:00:00Z > /dev/null
}
# commented BODY [USER] [TYPE] [IS_PR]: route an issue_comment.created event.
commented() {
  step route EVENT_NAME=issue_comment EVENT_ACTION=created ISSUE_NUMBER=8 IS_PR="${4:-false}" \
    ISSUE_USER=someone ISSUE_USER_TYPE=User ISSUE_ASSOC=NONE ISSUE_CREATED_AT=2026-11-27T09:00:00Z \
    COMMENT_BODY="$1" COMMENT_USER="${2:-maintainer-a}" COMMENT_USER_TYPE="${3:-User}" \
    COMMENT_ASSOC=MEMBER COMMENT_CREATED_AT=2026-11-27T11:00:00Z > /dev/null
}
mode() { get route mode; }

@test "TC-TENET-R-01: issues.opened -> review, automatic, actor = the issue author, time = the issue's" {
  opened author-a User MEMBER
  [ "$(mode)" = "review" ]
  [ "$(get route trigger)" = "auto" ]
  [ "$(get route actor)" = "author-a" ]
  [ "$(get route association)" = "MEMBER" ]
  [ "$(get route created_at)" = "2026-11-27T10:00:00Z" ]
  [ "$(get route is_pr)" = "false" ]
}

@test "TC-TENET-R-02: an issue opened by a bot is skipped (type Bot, or a [bot] login)" {
  opened renovate Bot
  [ "$(mode)" = "skip" ]
  opened 'some-app[bot]' User
  [ "$(mode)" = "skip" ]
}

@test "TC-TENET-R-03: issues events other than opened are skipped" {
  step route EVENT_NAME=issues EVENT_ACTION=edited ISSUE_NUMBER=7 IS_PR=false ISSUE_USER=a \
    ISSUE_USER_TYPE=User ISSUE_ASSOC=MEMBER ISSUE_CREATED_AT=2026-11-27T10:00:00Z > /dev/null
  [ "$(mode)" = "skip" ]
}

@test "TC-TENET-R-04: /tenet-check as the whole first line -> review on demand, actor = the commenter" {
  commented "/tenet-check"
  [ "$(mode)" = "review" ]
  [ "$(get route trigger)" = "command" ]
  [ "$(get route actor)" = "maintainer-a" ]
  [ "$(get route created_at)" = "2026-11-27T11:00:00Z" ]
  commented $'  /tenet-check \r\nthanks'
  [ "$(mode)" = "review" ]
}

@test "TC-TENET-R-05: near-miss commands are not commands" {
  for b in "/tenet-check please" "please /tenet-check" "/tenet-checking" "/Tenet-check" $'hello\n/tenet-check' "/vision-overrides x"; do
    commented "$b"
    [ "$(mode)" = "skip" ] || { echo "not skipped: $b"; return 1; }
  done
}

@test "TC-TENET-R-06: /tenet-check on a PR is a PR review" {
  commented "/tenet-check" maintainer-a User true
  [ "$(mode)" = "review" ]
  [ "$(get route is_pr)" = "true" ]
}

@test "TC-TENET-R-07: /vision-override needs a reason" {
  commented "/vision-override pilot-only experiment"
  [ "$(mode)" = "override" ]
  commented "/vision-override"
  [ "$(mode)" = "skip" ]
  commented "/vision-override    "
  [ "$(mode)" = "skip" ]
}

@test "TC-TENET-R-08: a command from a bot is skipped" {
  commented "/tenet-check" claude-app Bot
  [ "$(mode)" = "skip" ]
  commented "/tenet-check" 'claude-app[bot]' User
  [ "$(mode)" = "skip" ]
}

@test "TC-TENET-R-09: other events, a malformed login or a missing time are skipped" {
  step route EVENT_NAME=pull_request EVENT_ACTION=opened ISSUE_NUMBER=7 > /dev/null
  [ "$(mode)" = "skip" ]
  commented "/tenet-check" 'bad login;x'
  [ "$(mode)" = "skip" ]
  step route EVENT_NAME=issues EVENT_ACTION=opened ISSUE_NUMBER=7 IS_PR=false ISSUE_USER=a \
    ISSUE_USER_TYPE=User ISSUE_ASSOC=MEMBER ISSUE_CREATED_AT="" > /dev/null
  [ "$(mode)" = "skip" ]
  step route EVENT_NAME=issues EVENT_ACTION=opened ISSUE_NUMBER=abc IS_PR=false ISSUE_USER=a \
    ISSUE_USER_TYPE=User ISSUE_ASSOC=MEMBER ISSUE_CREATED_AT=2026-11-27T10:00:00Z > /dev/null
  [ "$(mode)" = "skip" ]
}

@test "TC-TENET-R-10: a skip emits no actor or number for later jobs" {
  commented "just a comment"
  [ "$(mode)" = "skip" ]
  [ -z "$(get route actor)" ]
  [ -z "$(get route number)" ]
}

@test "TC-TENET-R-11: auth-check on route's outputs: an untrusted actor fails, a write collaborator passes" {
  echo '{"permission":"read","role_name":"triage"}' > "$FIX/perm-outsider.json"
  echo '{"permission":"write","role_name":"write"}' > "$FIX/perm-teammate.json"
  run env EVENT_NAME=issue_comment ACTOR=outsider ASSOC=CONTRIBUTOR REPO="$REPO" bash "$AUTH"
  [ "$status" -ne 0 ]
  run env EVENT_NAME=issues ACTOR=outsider ASSOC=NONE REPO="$REPO" bash "$AUTH"
  [ "$status" -ne 0 ]
  run env EVENT_NAME=issues ACTOR=teammate ASSOC=CONTRIBUTOR REPO="$REPO" bash "$AUTH"
  [ "$status" -eq 0 ]
  # author_association never authorizes on its own: a MEMBER with read fails.
  echo '{"permission":"read","role_name":"read"}' > "$FIX/perm-member-a.json"
  run env EVENT_NAME=issues ACTOR=member-a ASSOC=MEMBER REPO="$REPO" bash "$AUTH"
  [ "$status" -ne 0 ]
  echo '{"permission":"write","role_name":"write"}' > "$FIX/perm-member-a.json"
  run env EVENT_NAME=issues ACTOR=member-a ASSOC=MEMBER REPO="$REPO" bash "$AUTH"
  [ "$status" -eq 0 ]
}

@test "TC-TENET-R-12: static: an untrusted author is skipped quietly only when automatic" {
  [ "$(yq '.jobs.review.steps[] | select(.id == "auth") | ."continue-on-error"' "$TENET_WF")" = "\${{ needs.route.outputs.trigger == 'auto' }}" ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "auth") | .with.actor' "$TENET_WF")" = '${{ needs.route.outputs.actor }}' ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "auth") | .uses' "$TENET_WF")" = 'aws-ia/abp-central/actions/auth-check@v1' ]
  # The first step after the auth check is gated on its success; every later step depends on
  # the fetch's output or on auth success.
  [ "$(yq '.jobs.review.steps[] | select(.id == "tenets") | .if' "$TENET_WF")" = "steps.auth.outcome == 'success'" ]
  has "$(yq '.jobs.review.steps[] | select(.id == "post") | .if' "$TENET_WF")" "steps.auth.outcome == 'success'"
  # Order: repo gate, token, auth, then everything else.
  [ "$(yq -o=json '[.jobs.review.steps[].name][0:3]' "$TENET_WF" | jq -c .)" = '["Repo property gate","Generate Claude App token","Authorization check"]' ]
}

@test "TC-TENET-R-13: static: jobs run only for their mode, and route has no token beyond read" {
  [ "$(yq '.jobs.review.if' "$TENET_WF")" = "needs.route.outputs.mode == 'review'" ]
  [ "$(yq '.jobs.override.if' "$TENET_WF")" = "needs.route.outputs.mode == 'override'" ]
  [ "$(yq -o=json '.jobs.route.permissions' "$TENET_WF" | jq -c .)" = '{"contents":"read"}' ]
  [ "$(yq '[.jobs.route.steps[] | select((.uses // "") | test("create-github-app-token|configure-aws-credentials"))] | length' "$TENET_WF")" -eq 0 ]
}

@test "TC-TENET-R-14: static: the caller triggers only on issues.opened and issue_comment.created" {
  [ -f "$CALLER" ] || skip "the template caller is in terraform-aws-template; run with that repo checked out next to this one"
  [ "$(yq -o=json '.on' "$CALLER" | jq -c .)" = '{"issues":{"types":["opened"]},"issue_comment":{"types":["created"]}}' ]
  none grep -nE '^\s*pull_request' "$CALLER"
  [ "$(yq -o=json '.permissions' "$CALLER" | jq -c .)" = '{"id-token":"write","contents":"read"}' ]
  [ "$(yq '.jobs.tenet-review.uses' "$CALLER")" = 'aws-ia/abp-central/.github/workflows/tf-module-ai-tenet-review.yml@v1' ]
  [ "$(yq '.jobs.tenet-review.secrets' "$CALLER")" = 'inherit' ]
  IF=$(yq '.jobs.tenet-review.if' "$CALLER")
  has "$IF" "github.event.issue.user.type != 'Bot'"
  has "$IF" "github.event.comment.user.type != 'Bot'"
  has "$IF" "startsWith(github.event.comment.body, '/tenet-check')"
  has "$IF" "startsWith(github.event.comment.body, '/vision-override')"
}

@test "TC-TENET-R-15: can fail: the static caller check rejects a pull_request_target trigger" {
  [ -f "$CALLER" ] || skip "the template caller is in terraform-aws-template; run with that repo checked out next to this one"
  C="${BATS_TEST_TMPDIR}/caller.yml"
  yq '.on.pull_request_target = {"types": ["opened"]}' "$CALLER" > "$C"
  [ "$(yq -o=json '.on' "$C" | jq -c .)" != '{"issues":{"types":["opened"]},"issue_comment":{"types":["created"]}}' ]
}
