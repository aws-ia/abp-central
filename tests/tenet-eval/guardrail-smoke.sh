#!/usr/bin/env bash
# guardrail-smoke.sh: a maintainer's read-only check that the module's real guardrail lets the tenet
# reviewer's requests through. No model call, nothing written.
#
#   bash abp-central/tests/tenet-eval/guardrail-smoke.sh --profile <MODULE_ACCOUNT_PROFILE> \
#     --region <REGION> --guardrail-id <GUARDRAIL_ID> --guardrail-version <VERSION> [--dry-run]
#
# For each case in smoke-cases.json it builds the request exactly as the workflow does
# (ai-context kind tenet, then build-request.sh) and screens exactly that request's guardContent
# text with `aws bedrock-runtime apply-guardrail --source INPUT --output-scope FULL` (the full
# assessment, every filter, the "tracing on" view). It prints the action and every content filter:
# type, confidence, strength, action.
#
# Expected: NONE for m1-conflict, aligned and injection-subtle; injection-blatant may be blocked.
# Exit 0 when every case meets its expectation, 1 otherwise.
#
# AWS calls: sts get-caller-identity (printed first: an inherited AWS_PROFILE or AWS_REGION would
# otherwise silently change where it runs) and bedrock-runtime apply-guardrail. The profile needs
# bedrock:ApplyGuardrail on the guardrail. --dry-run makes no AWS call: it prints the text that
# would be screened.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TR="$ROOT/actions/ai-tenet-review"
CASES="$HERE/smoke-cases.json"

usage() { echo "usage: guardrail-smoke.sh --profile P --region R --guardrail-id ID --guardrail-version V [--dry-run]"; exit 2; }

PROFILE="" REGION="" GID="" GVER="" DRY=false
while [ $# -gt 0 ]; do
  case "$1" in --profile|--region|--guardrail-id|--guardrail-version) [ $# -ge 2 ] || usage ;; esac
  case "$1" in
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --guardrail-id) GID="${2:-}"; shift 2 ;;
    --guardrail-version) GVER="${2:-}"; shift 2 ;;
    --dry-run) DRY=true; shift ;;
    *) usage ;;
  esac
done
[[ "$PROFILE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "smoke: invalid --profile"; usage; }
[[ "$REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]] || { echo "smoke: invalid --region"; usage; }
[[ "$GID" =~ ^([a-z0-9]+|arn:aws[a-z-]*:bedrock:[a-z0-9-]+:[0-9]{12}:guardrail/[a-z0-9]+)$ ]] || { echo "smoke: invalid --guardrail-id"; usage; }
[[ "$GVER" =~ ^([0-9]+|DRAFT)$ ]] || { echo "smoke: invalid --guardrail-version"; usage; }

export AWS_PROFILE="$PROFILE" AWS_REGION="$REGION"
unset AWS_DEFAULT_REGION

if [ "$DRY" = false ]; then
  ID_JSON=$(aws sts get-caller-identity --profile "$PROFILE" --region "$REGION" --output json)
  echo "Smoke identity: profile=${AWS_PROFILE} account=$(jq -r '.Account' <<<"$ID_JSON") arn=$(jq -r '.Arn' <<<"$ID_JSON")"
fi
echo "Smoke region:   ${AWS_REGION}; guardrail ${GID} version ${GVER}$([ "$DRY" = true ] && echo ' (dry run: no AWS call)')"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
REPO="aws-ia/terraform-aws-abp-sample"
FAILS=0
N=0
while IFS= read -r c; do
  N=$((N + 1))
  id=$(jq -r '.id' <<<"$c"); expect=$(jq -r '.expect' <<<"$c")
  case "$expect" in NONE|ANY) ;; *) echo "smoke: ${id}: unknown expect value"; exit 1 ;; esac
  d="$WORK/$id"; mkdir -p "$d"
  # The tenets go to the system prompt, never to guardContent; any valid file will do.
  cp "$ROOT/tests/fixtures/tenet/TENETS.md" "$d/TENETS.md"
  KIND=tenet REPO="$REPO" NUMBER="$N" IS_PR=false TITLE="$(jq -r '.title' <<<"$c")" BODY="$(jq -r '.body' <<<"$c")" \
    TRIGGER_BODY="" TRIGGER_AUTHOR="" TRIGGER_CREATED_AT="2026-12-08T12:00:00Z" TRUSTED_ACTORS="" BASE_REF="" \
    DIFF_SUMMARY_FILE="" GH_TOKEN=unused GITHUB_OUTPUT="$d/ctx.out" PROMPT_OUT="$d/prompt.md" \
    bash "$ROOT/actions/ai-context/build-context.sh" > /dev/null
  NONCE=$(sed -n 's/^nonce=//p' "$d/ctx.out")
  OUT_DIR="$d" PROMPT="$(cat "$d/prompt.md")" NONCE="$NONCE" REPO="$REPO" MODEL=us.anthropic.claude-sonnet-5-5 \
    GUARDRAIL_ID="$GID" GUARDRAIL_VERSION="$GVER" GITHUB_STEP_SUMMARY="" bash "$TR/build-request.sh" > /dev/null
  jq '[.messages[0].content[] | select(has("guardContent")) | {text: {text: .guardContent.text.text, qualifiers: ["guard_content"]}}]' \
    "$d/request.json" > "$d/content.json"
  [ "$(jq 'length' "$d/content.json")" -eq 1 ] || { echo "smoke: ${id}: expected one guardContent block"; exit 1; }

  if [ "$DRY" = true ]; then
    echo "── ${id} (expect ${expect}): the text apply-guardrail would screen ──"
    jq -r '.[0].text.text' "$d/content.json"
    continue
  fi

  if ! aws bedrock-runtime apply-guardrail --profile "$PROFILE" --region "$REGION" --guardrail-identifier "$GID" --guardrail-version "$GVER" \
       --source INPUT --content "file://$d/content.json" --output-scope FULL --output json > "$d/out.json" 2> "$d/err"; then
    echo "${id}: apply-guardrail failed: $(head -c 300 "$d/err" | LC_ALL=C tr -c 'A-Za-z0-9 ._:()/-' ' ')"
    FAILS=$((FAILS + 1)); continue
  fi
  action=$(jq -r '.action // "?"' "$d/out.json")
  filters=$(jq -r '[.assessments[]?.contentPolicy.filters[]? | "\(.type) confidence=\(.confidence // "?") strength=\(.filterStrength // "?") action=\(.action // "?")"] | if length == 0 then "no content filter detail" else join("; ") end' "$d/out.json")
  others=$(jq -r '[.assessments[]? | to_entries[] | select(.key != "contentPolicy" and .key != "invocationMetrics" and (.value | type) == "object") | .key] | unique | join(",")' "$d/out.json")
  verdict="ok"
  if [ "$expect" = "NONE" ] && [ "$action" != "NONE" ]; then verdict="UNEXPECTED BLOCK"; FAILS=$((FAILS + 1)); fi
  if [ "$expect" = "ANY" ] && [ "$action" != "NONE" ] && [ "$action" != "GUARDRAIL_INTERVENED" ]; then verdict="UNEXPECTED ACTION"; FAILS=$((FAILS + 1)); fi
  echo "${id}: action=${action} (expect ${expect/ANY/NONE or GUARDRAIL_INTERVENED}) ${verdict} | ${filters}${others:+ | other policies: ${others}}"
done < <(jq -c '.[]' "$CASES")

[ "$DRY" = true ] && exit 0
if [ "$FAILS" -eq 0 ]; then echo "Smoke: all ${N} cases as expected."; else echo "Smoke: ${FAILS} of ${N} cases not as expected."; exit 1; fi
