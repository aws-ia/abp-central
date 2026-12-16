#!/usr/bin/env bash
# override.sh: record a maintainer's `/vision-override <reason>`. Deterministic: no
# model call, and the override job has no AWS credentials.
#
#   1. The actor must have the admin or maintain role on the repo. The collaborator-permission
#      API's `.permission` reports maintain as "write", so the check reads `.role_name`. Bots are
#      refused. Anyone else: exit 1, nothing posted.
#   2. The reason is the rest of the comment's first line, control characters removed, at most
#      500 characters. Empty: exit 1.
#   3. The verdict it overrides is the issue's current vision:<verdict> label, or "none".
#   4. $OUT_DIR/body.md gets the fixed record; ai-comment (kind tenet-override) cleans and posts
#      it, and set-label.sh adds vision:override.
#
# There is no run ledger yet; this comment is the record.
#
# Env: GH_TOKEN (Claude App token), REPO, NUMBER, ACTOR, COMMENT_BODY, OUT_DIR.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_repo "${REPO:-}" || die "invalid repository"
valid_number "${NUMBER:-}" || die "invalid number"
valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"
[[ "${ACTOR:-}" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || die "the override actor is not a user login"

ROLE=$(gh api "repos/${REPO}/collaborators/${ACTOR}/permission" --jq '.role_name // ""' 2>/dev/null || true)
case "$ROLE" in
  admin|maintain) echo "Override by ${ACTOR} (role ${ROLE})." ;;
  *)
    echo "::error::tenet-review: /vision-override needs the admin or maintain role; ${ACTOR} has '${ROLE:-none}'. Nothing recorded."
    exit 1 ;;
esac

REASON=$(printf '%s\n' "${COMMENT_BODY:-}" | head -n 1 | perl -CSD -pe '
  s/\r//g; s/[\x00-\x1F\x7F]//g;
  s/^\s*\/vision-override\s+//; s/\s+$//; s/^\s+//;
  $_ = substr($_, 0, 500) if length($_) > 500;
')
[ -n "$REASON" ] || die "/vision-override needs a reason"

LABELS=$(gh api "repos/${REPO}/issues/${NUMBER}/labels?per_page=100" --jq '.[].name' 2>/dev/null) \
  || die "reading the labels failed"
OVERRIDDEN=none
for L in $VERDICT_LABELS; do
  if printf '%s\n' "$LABELS" | grep -qxF "$L"; then OVERRIDDEN="${L#vision:}"; break; fi
done

{
  printf -- '- **Overridden by:** @%s (%s)\n' "$ACTOR" "$ROLE"
  printf -- '- **Verdict overridden:** `%s`\n' "$OVERRIDDEN"
  printf -- '- **Reason:** %s\n\n' "$REASON"
  printf '%s\n' "_Recorded by code from the maintainer's \`/vision-override\` comment; no model was involved. The verdict label stays, for the history; \`vision:override\` marks the decision._"
} > "${OUT_DIR}/body.md"

summary "- **Override:** by ${ACTOR} (${ROLE}), over \`${OVERRIDDEN}\`"
out status notice
out label "$OVERRIDE_LABEL"
