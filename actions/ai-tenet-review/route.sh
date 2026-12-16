#!/usr/bin/env bash
# route.sh: decide what the tenet reviewer does for this event. No token, no API call.
#
#   issues.opened                        -> mode=review  trigger=auto     (actor = issue author)
#   issue_comment, first line exactly
#     "/tenet-check"                     -> mode=review  trigger=command  (issue or PR)
#   issue_comment, first line
#     "/vision-override <reason>"        -> mode=override trigger=command
#   anything else, or a bot actor        -> mode=skip
#
# There is no pull_request* trigger: the platform prohibits pull_request_target, and a fork PR's
# pull_request run has no OIDC token or secrets. PRs are reviewed on demand.
#
# Who may run it is decided after this, by actions/auth-check (review) or override.sh's role
# check (override). This script only parses the event.
#
# Env: EVENT_NAME, EVENT_ACTION, ISSUE_NUMBER, IS_PR ("true"/"false"), ISSUE_USER,
#      ISSUE_USER_TYPE, ISSUE_ASSOC, ISSUE_CREATED_AT, COMMENT_BODY, COMMENT_USER,
#      COMMENT_USER_TYPE, COMMENT_ASSOC, COMMENT_CREATED_AT.
# Outputs: mode, trigger, number, is_pr, actor, association, created_at.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

skip() {
  echo "Tenet review: nothing to do ($1)."
  summary "- Tenet review skipped: $1"
  out mode skip
  exit 0
}

valid_number "${ISSUE_NUMBER:-}" || skip "no issue or PR number in the event"
IS_PR_OUT=false
[ "${IS_PR:-}" = "true" ] && IS_PR_OUT=true

# first_line: the comment's first line, CR removed, outer whitespace trimmed.
first_line() { printf '%s\n' "${COMMENT_BODY:-}" | head -n 1 | tr -d '\r' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'; }

case "${EVENT_NAME:-}" in
  issues)
    [ "${EVENT_ACTION:-}" = "opened" ] || skip "issues event is not 'opened'"
    [ "$IS_PR_OUT" = "false" ] || skip "issues event for a PR"
    [ "${ISSUE_USER_TYPE:-}" != "Bot" ] || skip "the author is a bot"
    case "${ISSUE_USER:-}" in *"[bot]") skip "the author is a bot" ;; esac
    MODE=review; TRIGGER=auto
    ACTOR="${ISSUE_USER:-}"; ASSOC="${ISSUE_ASSOC:-}"; AT="${ISSUE_CREATED_AT:-}"
    ;;
  issue_comment)
    [ "${EVENT_ACTION:-}" = "created" ] || skip "comment event is not 'created'"
    [ "${COMMENT_USER_TYPE:-}" != "Bot" ] || skip "the commenter is a bot"
    case "${COMMENT_USER:-}" in *"[bot]") skip "the commenter is a bot" ;; esac
    LINE=$(first_line)
    if [ "$LINE" = "/tenet-check" ]; then
      MODE=review
    elif [[ "$LINE" =~ ^/vision-override[[:space:]]+[^[:space:]] ]]; then
      MODE=override
    else
      skip "the comment is not a tenet command"
    fi
    TRIGGER="command"
    ACTOR="${COMMENT_USER:-}"; ASSOC="${COMMENT_ASSOC:-}"; AT="${COMMENT_CREATED_AT:-}"
    ;;
  *) skip "event ${EVENT_NAME:-<none>} is not handled" ;;
esac

[[ "$ACTOR" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || skip "the actor login is not a user login"
[[ "$ASSOC" =~ ^[A-Z_]*$ ]] || ASSOC=""
[[ "$AT" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] || skip "the event has no valid timestamp"

out mode "$MODE"
out trigger "$TRIGGER"
out number "$ISSUE_NUMBER"
out is_pr "$IS_PR_OUT"
out actor "$ACTOR"
out association "$ASSOC"
out created_at "$AT"
summary "- Tenet review: mode \`${MODE}\` (${TRIGGER}) on #${ISSUE_NUMBER}$([ "$IS_PR_OUT" = true ] && echo ' (PR)')"
