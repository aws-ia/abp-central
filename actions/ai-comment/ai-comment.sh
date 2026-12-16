#!/usr/bin/env bash
# ai-comment.sh — post the AI workflow's one comment, from code.
#
# Claude has no posting tool. This step decides what is posted:
#   1. check-tools.sh always runs and logs the effective tool list.
#   2. STATUS != pass (the honest-result step): post a fixed "did not complete" notice (also
#      when the tool check failed, e.g. Claude never started); exit 1 if the tool check failed.
#   3. The tool check failed on a completed run: post a fixed "withheld" notice and fail
#      (exit 1). No model text is posted.
#   4. Otherwise: take the final result text, clean it (clean-comment.sh), add a fixed header
#      (no @mention, no actor name) and post it as one new issue/PR comment.
#
# Env: GH_TOKEN (Claude App token, comment scope), REPO, NUMBER, KIND (review|triage),
#      EXECUTION_FILE, STATUS, RUN_URL, ACTION_PATH. Optional: DRY_RUN_FILE (tests: write the
#      body there instead of posting).
#
# The tenet reviewer (KIND tenet | tenet-override) has no Claude
# execution file: its body is rendered by code (BODY_FILE), from a validated verdict or as a fixed
# notice. For KIND=tenet, when a model call was made (REQUEST_FILE set), check-converse.sh proves
# the call had no tools, in place of check-tools.sh, and a failure withholds the body. STATUS is
# pass (a verdict), notice (a fixed notice) or fail. The whole body is cleaned either way.
set -euo pipefail

die() { echo "::error::$1"; exit 1; }

[[ "${REPO:-}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "ai-comment: invalid repository"
[[ "${NUMBER:-}" =~ ^[0-9]+$ ]] || die "ai-comment: invalid issue/PR number"
case "${KIND:-}" in
  review) TITLE="### 🤖 ABP AI review (advisory)" ;;
  triage) TITLE="### 🤖 ABP issue triage (advisory)" ;;
  tenet) TITLE="### 🤖 ABP tenet review (advisory)" ;;
  tenet-override) TITLE="### 🧭 ABP tenet review: override recorded" ;;
  *) die "ai-comment: KIND must be review, triage, tenet or tenet-override" ;;
esac
[[ "${RUN_URL:-}" =~ ^https://[A-Za-z0-9./_-]+$ ]] || RUN_URL=""

summary() { if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; fi; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
BODY="${WORK}/body.md"

HEADER="${TITLE}"
[ -n "$RUN_URL" ] && HEADER="${HEADER} · [run](${RUN_URL})"

post() {
  if [ -n "${DRY_RUN_FILE:-}" ]; then
    cp "$BODY" "$DRY_RUN_FILE"
  else
    jq -n --rawfile body "$BODY" '{body: $body}' \
      | gh api --method POST "repos/${REPO}/issues/${NUMBER}/comments" --input - > /dev/null \
      || die "ai-comment: posting the comment failed"
  fi
  echo "Posted one comment on #${NUMBER}."
}

summary "## AI output controls"
summary ""

# ── Tenet reviewer: code-rendered body ─────────────────────────────────────────────────
if [ "$KIND" = "tenet" ] || [ "$KIND" = "tenet-override" ]; then
  TOOLS_OK=true
  if [ "$KIND" = "tenet" ] && [ -n "${REQUEST_FILE:-}" ]; then
    bash "${ACTION_PATH}/check-converse.sh" "$REQUEST_FILE" "${RESPONSE_FILE:-}" || TOOLS_OK=false
  fi
  if [ "${STATUS:-fail}" = "fail" ]; then
    {
      printf '%s\n\n' "$HEADER"
      printf '%s\n' "❌ The tenet review did not complete, so there is no verdict. A step failed before or during the model call (for example a GitHub API error, the Bedrock call being denied, or missing guardrail settings); see the run log. A maintainer can re-run it with \`/tenet-check\`."
    } > "$BODY"
    post
    summary "- **Posted:** the fixed \"did not complete\" notice (no model text)"
    [ "$TOOLS_OK" = "true" ] || exit 1
    exit 0
  fi
  if [ "$TOOLS_OK" != "true" ]; then
    {
      printf '%s\n\n' "$HEADER"
      printf '%s\n' "⚠️ Output withheld: the model call for this run did not pass the tool check (Converse without tools, with the guardrail), so nothing the model wrote is posted. A maintainer should check the run log (\"Tool check\")."
    } > "$BODY"
    post
    summary "- **Posted:** the fixed \"withheld\" notice (no model text)"
    exit 1
  fi
  case "${STATUS:-}" in pass|notice) ;; *) die "ai-comment: STATUS must be pass, notice or fail" ;; esac
  [ "$KIND" = "tenet-override" ] && [ "$STATUS" != "notice" ] && die "ai-comment: an override is a notice"
  # Fail closed on wiring: a verdict (model text) is only posted after the tool check, so it needs
  # both files; a response without its request (guardrail, invalid) can't be checked either.
  if [ "$KIND" = "tenet" ] && [ "$STATUS" = "pass" ] && { [ -z "${REQUEST_FILE:-}" ] || [ -z "${RESPONSE_FILE:-}" ]; }; then
    die "ai-comment: a tenet verdict needs the Converse request and response files (tool check)"
  fi
  if [ -n "${RESPONSE_FILE:-}" ] && [ -z "${REQUEST_FILE:-}" ]; then
    die "ai-comment: a Converse response without its request can't be checked"
  fi
  [ -n "${BODY_FILE:-}" ] && [ -s "$BODY_FILE" ] || die "ai-comment: no body file"
  STATS="${WORK}/stats"
  {
    printf '%s\n\n' "$HEADER"
    bash "${ACTION_PATH}/clean-comment.sh" < "$BODY_FILE" 2> "$STATS"
  } > "$BODY"
  echo "Output cleaning: $(grep '^clean:' "$STATS" | tail -1 | sed 's/^clean: //')"
  summary "- **Output cleaning:** $(grep '^clean:' "$STATS" | tail -1 | sed 's/^clean: //')"
  post
  summary "- **Posted:** one comment, cleaned (${STATUS})"
  exit 0
fi

TOOLS_OK=true
bash "${ACTION_PATH}/check-tools.sh" "${EXECUTION_FILE:-}" || TOOLS_OK=false

# A failed run gets the "did not complete" notice even when the tool check failed too: when
# the Claude step ran but Claude never got going (a Bedrock or Guardrail error before the init
# message), "tool set did not match" would mislead. (If an earlier step fails, e.g. OIDC, the
# Claude step is skipped and this action doesn't run at all.) No model text either way; a tool-check failure still
# fails the step.
if [ "${STATUS:-fail}" != "pass" ]; then
  {
    printf '%s\n\n' "$HEADER"
    printf '%s\n' "❌ The run did not complete, so there is no reliable result. Common causes: the turn limit, the Bedrock Guardrail blocking the request, or missing credentials. A maintainer can re-run it."
  } > "$BODY"
  post
  summary "- **Posted:** the fixed \"did not complete\" notice (no model text)"
  [ "$TOOLS_OK" = "true" ] || exit 1
  exit 0
fi

if [ "$TOOLS_OK" != "true" ]; then
  {
    printf '%s\n\n' "$HEADER"
    printf '%s\n' "⚠️ Output withheld: Claude's tool set for this run did not match the read-only allowlist, so nothing the model wrote is posted. A maintainer should check the run log (\"Tool check\")."
  } > "$BODY"
  post
  summary "- **Posted:** the fixed \"withheld\" notice (no model text)"
  exit 1
fi

RESULT="${WORK}/result.md"
jq -r '[(if type == "array" then .[] else . end) | objects | select(.type == "result")] | last | (.result // "") | if test("\\S") then . else empty end' \
  "$EXECUTION_FILE" > "$RESULT" 2>/dev/null || : > "$RESULT"

if [ ! -s "$RESULT" ]; then
  {
    printf '%s\n\n' "$HEADER"
    printf '%s\n' "The run completed but produced no text to post."
  } > "$BODY"
  post
  summary "- **Posted:** the fixed \"no text\" notice"
  exit 0
fi

STATS="${WORK}/stats"
{
  printf '%s\n\n' "$HEADER"
  bash "${ACTION_PATH}/clean-comment.sh" < "$RESULT" 2> "$STATS"
} > "$BODY"

STATS_LINE=$(grep '^clean:' "$STATS" | tail -1 || true)
REDACTIONS=$(printf '%s' "$STATS_LINE" | sed -n 's/.*redactions=\([0-9]*\).*/\1/p')
MENTIONS=$(printf '%s' "$STATS_LINE" | sed -n 's/.*mentions=\([0-9]*\).*/\1/p')
TRUNC=$(printf '%s' "$STATS_LINE" | sed -n 's/.*truncated=\([a-z]*\).*/\1/p')
echo "Output cleaning: mentions neutralised ${MENTIONS:-?}, redactions ${REDACTIONS:-?}, truncated ${TRUNC:-?}"
summary "- **Output cleaning:** mentions neutralised ${MENTIONS:-?}, redactions ${REDACTIONS:-?}, truncated ${TRUNC:-?}"

post
summary "- **Posted:** one comment, cleaned"
