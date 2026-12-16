#!/usr/bin/env bash
# call-model.sh: send $OUT_DIR/request.json to Bedrock Converse; the response goes to
# $OUT_DIR/response.json. A review's model call: once, plus at most one retry of the same
# request after a parse rejection (the workflow's `retry` step). No GitHub token is in
# this step's env.
#
# The request file is passed whole (--cli-input-json), so what check-converse.sh inspects is
# exactly what was sent. Credentials: the job's OIDC role (configure-aws-credentials).
#
# Env: OUT_DIR, AWS_REGION.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"
[ -f "${OUT_DIR}/request.json" ] || die "no request.json"
[[ "${AWS_REGION:-}" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]] || die "invalid AWS_REGION"

# The retry sends the same request.json again. The first, rejected answer is kept as
# response.1.json, for the run's files only: it is never validated again or posted.
if [ -f "${OUT_DIR}/response.json" ]; then mv "${OUT_DIR}/response.json" "${OUT_DIR}/response.1.json"; fi

if ! aws bedrock-runtime converse --region "$AWS_REGION" --output json \
     --cli-input-json "file://${OUT_DIR}/request.json" > "${OUT_DIR}/response.json" 2> "${OUT_DIR}/converse.err"; then
  # The error text is AWS's, not the model's; print a safe one-line form only.
  echo "::error::tenet-review: the Converse call failed: $(head -c 300 "${OUT_DIR}/converse.err" | LC_ALL=C tr -c 'A-Za-z0-9 ._:()/-' ' ')"
  rm -f "${OUT_DIR}/response.json"
  exit 1
fi
echo "Converse: stopReason=$(jq -r '.stopReason // "?"' "${OUT_DIR}/response.json" | LC_ALL=C tr -c 'a-z_\n' '?'), tokens in/out $(jq -r '"\(.usage.inputTokens // "?")/\(.usage.outputTokens // "?")"' "${OUT_DIR}/response.json")"
