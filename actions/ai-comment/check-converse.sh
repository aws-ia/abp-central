#!/usr/bin/env bash
# check-converse.sh <request.json> [response.json]: run-time proof that the tenet reviewer's
# model call had no tools, the Converse sibling of check-tools.sh.
#
# Passes only if
#   - the request's keys are a subset of: modelId system messages inferenceConfig guardrailConfig
#     (so no toolConfig, no additionalModelRequestFields, no promptVariables);
#   - guardrailConfig.guardrailIdentifier and .guardrailVersion are set (F6);
#   - no message content block is a toolUse or toolResult;
#   - when a response is given: no toolUse block in it, and stopReason is end_turn, max_tokens or
#     guardrail_intervened.
# Anything else, or unreadable JSON, fails closed (exit 1); the caller then posts no model text.
set -euo pipefail

REQ="${1:-}"
RESP="${2:-}"

summary() { if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; fi; }
fail() {
  echo "::error::Tool check failed: $1"
  summary "- ❌ **Tool check:** $1"
  exit 1
}
safe() { LC_ALL=C tr -c 'A-Za-z0-9._, -' '?' | cut -c1-200; }

[ -n "$REQ" ] && [ -f "$REQ" ] || fail "no Converse request file"
jq -e 'type == "object"' "$REQ" > /dev/null 2>&1 || fail "the request is not a JSON object"

EXTRA=$(jq -r '[keys[] | select(IN("modelId", "system", "messages", "inferenceConfig", "guardrailConfig") | not)] | join(", ")' "$REQ")
[ -z "$EXTRA" ] || fail "the request has keys outside the allowed set: $(printf '%s' "$EXTRA" | safe)"
jq -e '(.guardrailConfig.guardrailIdentifier // "" | tostring | length > 0) and (.guardrailConfig.guardrailVersion // "" | tostring | length > 0)' "$REQ" > /dev/null \
  || fail "the request has no guardrail"
jq -e '[.messages[]?.content[]? | objects | select(has("toolUse") or has("toolResult"))] | length == 0' "$REQ" > /dev/null \
  || fail "the request carries tool blocks"

if [ -n "$RESP" ]; then
  [ -f "$RESP" ] || fail "no Converse response file"
  jq -e 'type == "object"' "$RESP" > /dev/null 2>&1 || fail "the response is not a JSON object"
  jq -e '[.output.message.content[]? | objects | select(has("toolUse"))] | length == 0' "$RESP" > /dev/null \
    || fail "the response contains a toolUse block"
  STOP=$(jq -r '.stopReason // ""' "$RESP")
  case "$STOP" in
    end_turn|max_tokens|guardrail_intervened) ;;
    *) fail "unexpected stopReason: $(printf '%s' "${STOP:-<none>}" | safe)" ;;
  esac
fi

echo "Model tools this run: none (Converse request without toolConfig; no tool blocks)."
summary "- ✅ **Tool check:** model tools this run: none (Converse, no toolConfig, guardrail set)"
