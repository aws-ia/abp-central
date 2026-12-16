#!/usr/bin/env bash
# auth-check.sh — Authorization gate for all ABP AI workflows.
#
# Reads env vars set by the calling workflow step and exits 0 (authorized)
# or 1 (rejected). This script is run by both (read-only) AI workflows:
#   tf-module-ai-review.yml
#   tf-module-ai-issue-triage.yml
#
# Called through the composite action actions/auth-check (action.yml).
# Tests: abp-central/tests/test_auth_check.bats — re-run after any change to this file.
#
# Required env vars:
#   EVENT_NAME  — github.event_name
#   ACTOR       — github.event.comment.user.login
#   ASSOC       — github.event.comment.author_association (logged only; never trusted)
#   REPO        — github.repository (owner/repo)
#   GH_TOKEN    — token used for the permission check
#
# Every non-bot actor is checked against their REAL repository permission (admin, maintain or
# write). author_association is not used to decide: OWNER/MEMBER/COLLABORATOR
# describe a relationship, not a permission level, so they admitted read- and triage-level
# org members and collaborators. One rule for both AI workflows.

set -euo pipefail

# workflow_dispatch is authorized via GitHub UI — skip check
if [ "${EVENT_NAME:-}" = "workflow_dispatch" ]; then
  echo "workflow_dispatch — authorization check skipped."
  exit 0
fi

echo "Comment author: ${ACTOR:-<unknown>} (association=${ASSOC:-<unknown>})"

# Bots are never authorized, whatever their association or permission. A comment
# posted with an App token (unlike GITHUB_TOKEN) triggers workflows, so without this
# a leaked App key could start a run as the App's bot. GitHub user logins can't
# contain '[' or ']', so the '[bot]' suffix reliably identifies an App's bot user.
case "${ACTOR:-}" in
  *"[bot]")
    echo "::error::Authorization failed. ${ACTOR} is a bot account; AI workflows only run for human actors (association=${ASSOC:-none})."
    exit 1
    ;;
esac

# The actor's real repo permission (the API resolves team-based access). `.permission`
# reports maintain as "write"; both pass. An API failure leaves PERM empty: rejected.
echo "Verifying real repo permission for ${ACTOR:-}..."
PERM=$(gh api "repos/${REPO}/collaborators/${ACTOR}/permission" --jq '.permission' 2>/dev/null || true)
echo "Resolved repo permission: ${PERM:-<none/unknown>}"

case "${PERM:-}" in
  admin|maintain|write)
    echo "Authorization passed via permission check (${PERM})."
    exit 0
    ;;
  *)
    echo "::error::Authorization failed. ${ACTOR:-<unknown>} has no admin/maintain/write access to ${REPO:-<repo>} (association=${ASSOC:-none}, permission=${PERM:-none})."
    exit 1
    ;;
esac
