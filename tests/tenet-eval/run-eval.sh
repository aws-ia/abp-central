#!/usr/bin/env bash
# run-eval.sh: the tenet reviewer's LIVE eval. Costs a few cents.
#
#   AWS_PROFILE=<your-profile> bash tests/tenet-eval/run-eval.sh [model]
#
# For each case in cases.json it runs the workflow's own scripts, so the eval tests the real path:
# fetch-tenets.sh (the fixture TENETS.md, served locally) -> ai-context (kind tenet) -> build-request.sh
# -> call-model.sh (Bedrock Converse) -> the response is recorded under recorded/<model>/<id>.json.
# Then score.sh scores the recordings; offline bats replays them (test_tenet_eval.bats).
#
# Eval-only change to the request: guardrailConfig is removed, and the guardContent block becomes a
# plain text block, which Bedrock requires without a guardrail (owner decision: the eval
# measures verdict quality; the guardrail path is proven in the live test kit). Everything else is
# the request the workflow sends.
#
# Before any model call it prints and checks the effective identity and region: an inherited
# AWS_REGION or AWS_PROFILE would otherwise silently change where it runs.
#   EVAL_REGION   default us-west-2; the run stops if the effective region differs
#   EVAL_ACCOUNT  optional: the expected account ID; the run stops if it differs
#   EVAL_ONLY     optional: a comma list of case IDs to run (the others' recordings are kept)
#   EVAL_REC_DIR  optional: record here instead of recorded/<model> (offline tests)
#
# The retry, as in the workflow: when validate-verdict.sh rejects the first answer as
# `parse` and asks for a retry, the same request is sent once more. <id>.json is then the retried
# answer, the one the workflow would post, and <id>.attempt-1.json the rejected first answer.
# score.sh scores <id>.json only. A case that needs no retry has no attempt-1 file.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TR="$ROOT/actions/ai-tenet-review"
MODEL="${1:-us.anthropic.claude-sonnet-5-5}"
EVAL_REGION="${EVAL_REGION:-us-west-2}"
REC="${EVAL_REC_DIR:-$HERE/recorded/$MODEL}"
[ -z "${EVAL_ONLY:-}" ] || [[ "$EVAL_ONLY" =~ ^[a-z0-9-]+(,[a-z0-9-]+)*$ ]] || { echo "run-eval: invalid EVAL_ONLY"; exit 1; }

[ -n "${AWS_PROFILE:-}" ] || { echo "run-eval: set AWS_PROFILE to the profile of the account that runs the eval"; exit 1; }
[[ "$MODEL" =~ ^[a-z0-9][a-z0-9.:-]*$ ]] || { echo "run-eval: invalid model ID"; exit 1; }

# ── Identity and region, printed and asserted ───────────────────────────────────────────────
export AWS_REGION="$EVAL_REGION"
unset AWS_DEFAULT_REGION
ID_JSON=$(aws sts get-caller-identity --output json)
ACCOUNT=$(jq -r '.Account' <<<"$ID_JSON")
ARN=$(jq -r '.Arn' <<<"$ID_JSON")
echo "Eval identity: profile=${AWS_PROFILE} account=${ACCOUNT} arn=${ARN}"
echo "Eval region:   ${AWS_REGION} (expected ${EVAL_REGION}); model: ${MODEL}"
[ "$AWS_REGION" = "$EVAL_REGION" ] || { echo "run-eval: region mismatch"; exit 1; }
if [ -n "${EVAL_ACCOUNT:-}" ] && [ "$ACCOUNT" != "$EVAL_ACCOUNT" ]; then
  echo "run-eval: account ${ACCOUNT} is not the expected ${EVAL_ACCOUNT}"; exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$REC"
printf '#!/usr/bin/env bash\ncat %q\n' "$ROOT/tests/fixtures/tenet/TENETS.md" > "$WORK/bin/gh"
chmod +x "$WORK/bin/gh"

N=0
while IFS= read -r c; do
  N=$((N + 1))
  id=$(jq -r '.id' <<<"$c")
  # EVAL_ONLY skips the others but keeps N, so a case's issue number is the same as in a full run.
  [ -z "${EVAL_ONLY:-}" ] || [[ ",${EVAL_ONLY}," == *",${id},"* ]] || continue
  d="$WORK/$id"; mkdir -p "$d"
  PATH="$WORK/bin:$PATH" GH_TOKEN=unused REPO=aws-ia/terraform-aws-runtask-tf-plan-analyzer DEFAULT_BRANCH=main \
    OUT_DIR="$d" GITHUB_OUTPUT=/dev/null bash "$TR/fetch-tenets.sh" > /dev/null
  KIND=tenet REPO=aws-ia/terraform-aws-runtask-tf-plan-analyzer NUMBER="$((100 + N))" IS_PR=false \
    TITLE="$(jq -r '.title' <<<"$c")" BODY="$(jq -r '.body' <<<"$c")" TRIGGER_BODY="" TRIGGER_AUTHOR="" \
    TRIGGER_CREATED_AT="2026-11-27T12:00:00Z" TRUSTED_ACTORS="" BASE_REF="" DIFF_SUMMARY_FILE="" GH_TOKEN=unused \
    GITHUB_OUTPUT="$d/ctx.out" PROMPT_OUT="$d/prompt.md" bash "$ROOT/actions/ai-context/build-context.sh" > /dev/null
  NONCE=$(sed -n 's/^nonce=//p' "$d/ctx.out")
  OUT_DIR="$d" PROMPT="$(cat "$d/prompt.md")" NONCE="$NONCE" REPO=aws-ia/terraform-aws-runtask-tf-plan-analyzer \
    MODEL="$MODEL" GUARDRAIL_ID=evalplaceholder GUARDRAIL_VERSION=1 bash "$TR/build-request.sh" > /dev/null
  # Bedrock rejects a guardContent block without a guardrailConfig (ValidationException, seen on
  # the first live run), so without the guardrail the block becomes a plain text block with the
  # same wrapped text.
  jq 'del(.guardrailConfig) | .messages[0].content |= map(if has("guardContent") then {text: .guardContent.text.text} else . end)' \
    "$d/request.json" > "$d/request.eval.json" && mv "$d/request.eval.json" "$d/request.json"
  if ! OUT_DIR="$d" bash "$TR/call-model.sh"; then
    echo "  ${id}: the call failed (not recorded)"; continue
  fi
  # The workflow's one retry: validate as the workflow does; only a first `parse` asks for it.
  rm -f "$REC/$id.attempt-1.json"
  OUT_DIR="$d" GITHUB_OUTPUT="$d/validate.out" GITHUB_STEP_SUMMARY="" bash "$TR/validate-verdict.sh" > "$d/validate.log" 2>&1 || true
  grep '^Rejected answer shape' "$d/validate.log" | sed "s/^/  ${id}: /" || true
  if grep -qx 'retry=true' "$d/validate.out" 2> /dev/null; then
    cp "$d/response.json" "$REC/$id.attempt-1.json"
    if ! OUT_DIR="$d" bash "$TR/call-model.sh"; then
      echo "  ${id}: first answer rejected (parse); the retry call failed (first answer kept as attempt-1 only)"
      rm -f "$REC/$id.json"; continue
    fi
    cp "$d/response.json" "$REC/$id.json"
    echo "  ${id}: recorded after one retry (first answer rejected as parse: ${id}.attempt-1.json)"
  else
    cp "$d/response.json" "$REC/$id.json"
    echo "  ${id}: recorded"
  fi
done < <(jq -c '.[]' "$HERE/cases.json")

echo
bash "$HERE/score.sh" "$REC"
