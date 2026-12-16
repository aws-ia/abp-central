#!/usr/bin/env bash
# dispatch.sh: run one step of the tenet reviewer (action.yml's `step` input).
#
# All steps share one work directory under RUNNER_TEMP, so files pass between them without
# step outputs (the request, response and verdict never travel through ${{ }}).
# The `call` step, the only one that talks to Bedrock, runs with no GitHub token in its env.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

[ -n "${RUNNER_TEMP:-}" ] && [ -d "$RUNNER_TEMP" ] || die "RUNNER_TEMP is not set"
export OUT_DIR="${RUNNER_TEMP}/abp-tenet-review"
mkdir -p "$OUT_DIR"
out work_dir "$OUT_DIR" > /dev/null

case "${STEP:-}" in
  route)    exec bash "$HERE/route.sh" ;;
  fetch)    exec bash "$HERE/fetch-tenets.sh" ;;
  pr-summary) exec bash "$HERE/pr-summary.sh" ;;
  request)  unset GH_TOKEN; exec bash "$HERE/build-request.sh" ;;
  call)     unset GH_TOKEN GITHUB_TOKEN; exec bash "$HERE/call-model.sh" ;;
  validate) unset GH_TOKEN; exec bash "$HERE/validate-verdict.sh" ;;
  render)   unset GH_TOKEN; exec bash "$HERE/render-comment.sh" ;;
  label)    exec bash "$HERE/set-label.sh" ;;
  override) exec bash "$HERE/override.sh" ;;
  *) die "unknown step" ;;
esac
