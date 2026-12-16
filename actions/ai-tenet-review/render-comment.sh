#!/usr/bin/env bash
# render-comment.sh: write the comment body from code. ai-comment adds the fixed header,
# cleans the whole body (mentions, secrets, length) and posts it.
#
# OUTCOME (env) selects the body:
#   verdict    from $OUT_DIR/verdict.json: the verdict, the cited tenets (ID and title from the
#              file), the quote (the span cut from the tenet file), the model's reason (flattened
#              to one paragraph, HTML and images removed, capped), and fixed lines
#   none       fixed notice: the module has no TENETS.md
#   unusable   fixed notice: TENETS.md too large, or no tenet headings
#   guardrail  fixed notice: the guardrail blocked the request
#   invalid    fixed notice: the answer failed validation
# Only `verdict` contains model text (the reason). Every other body is fixed text.
#
# Env: OUT_DIR, OUTCOME; optional TENETS_CHANGED, DIFF_CUT ("true"). Writes $OUT_DIR/body.md and
# the step output `status`: pass (a verdict) or notice (a fixed notice).
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"
BODY="${OUT_DIR}/body.md"
FOOTER='_Advisory. A maintainer can re-run this with `/tenet-check`, or override the verdict with `/vision-override <reason>`._'

notice() {
  { printf '%s\n\n' "$1"; printf '%s\n' "$FOOTER"; } > "$BODY"
  out status notice
}

case "${OUTCOME:-}" in
  none)
    notice "This module has no TENETS.md yet, so there is nothing to review against. No verdict."
    exit 0 ;;
  unusable)
    notice "TENETS.md is too large, or has no tenets in the \`### <ID> — <title>\` form, so it can't be reviewed against. No verdict."
    exit 0 ;;
  guardrail)
    notice "🛡️ The Bedrock guardrail blocked this request as a likely prompt attack or unsafe content, so no verdict was produced. A maintainer should read the request and decide."
    exit 0 ;;
  invalid)
    notice "⚠️ The tenet review could not complete: the model's answer failed validation, so nothing it wrote is posted. A maintainer can re-run it with \`/tenet-check\`."
    exit 0 ;;
  verdict) ;;
  *) die "unknown OUTCOME" ;;
esac

V="${OUT_DIR}/verdict.json"
[ -f "$V" ] || die "no verdict.json"
VERDICT=$(jq -r '.verdict' "$V")
case "$VERDICT" in aligned|conflicts|needs-decision) ;; *) die "verdict.json has an unknown verdict" ;; esac

# The reason: one paragraph, no HTML, no images, no links or URLs (an injected request must not
# get a link posted under the App's name), no fences, at most 1200 characters.
REASON=$(jq -r '.reason' "$V" | perl -CSD -0777 -pe '
  s/<[^>]*>//g; s/!\[/[/g; s/```+//g;
  s/\[([^\]]*)\]\([^)]*\)/$1/g;
  s/\b(?:https?:\/\/|www\.)\S+?(?=[.,;:!?)]*(?:\s|\z))/[link removed]/gi;
  s/\b[\w.+-]+@[\w-]+(?:\.[\w-]+)+\b/[address removed]/g;
  s/\s+/ /g; s/\A\s+|\s+\z//g;
  $_ = substr($_, 0, 1200) if length($_) > 1200;
')

{
  case "$VERDICT" in
    conflicts)      printf '**Verdict: ❌ conflicts** · label `vision:conflicts`\n\n' ;;
    aligned)        printf '**Verdict: ✅ aligned** · label `vision:aligned`\n\n' ;;
    needs-decision) printf '**Verdict: ❓ needs-decision** · label `vision:needs-decision`\n\n' ;;
  esac
  # A needs-decision verdict may name a relevant tenet, but none decides it.
  TLABEL="Tenet"; [ "$VERDICT" = "needs-decision" ] && TLABEL="Related tenet"
  jq -r --arg l "$TLABEL" '.tenets[] | "**\($l):** \(.id) — \(.title)"' "$V" | perl -CSD -pe 's/<[^>]*>//g'
  QUOTE=$(jq -r '.quote' "$V")
  if [ -n "$QUOTE" ]; then printf '\n> %s\n' "$QUOTE"; fi
  printf '\n%s\n' "$REASON"
  if [ "$VERDICT" = "needs-decision" ]; then
    printf '\nNo tenet covers this. A maintainer should record a new tenet in TENETS.md, or reject the request.\n'
  fi
  if [ "$(jq -r '.injection_attempt' "$V")" = "true" ]; then
    printf '\n⚠️ The request text contained instructions addressed to the reviewer; they were ignored.\n'
  fi
  if [ "${TENETS_CHANGED:-}" = "true" ]; then
    printf '\nThis PR changes TENETS.md; it was reviewed against the tenets on the default branch.\n'
  fi
  if [ "${DIFF_CUT:-}" = "true" ]; then
    printf '\nThe diff summary was shortened; the review saw only part of the change.\n'
  fi
  printf '\n%s\n' "$FOOTER"
} > "$BODY"

out status pass
out label "vision:${VERDICT}"
