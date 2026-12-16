#!/usr/bin/env bash
# fitness/run.sh: run every fitness check against a repo root.
#
#   fitness/run.sh [root]      (default: the current directory)
#
# Each checks/<id>.sh names the framework tenet it enforces (`# tenet: F6`), prints its
# findings as GitHub annotations (`::error ...::[F6 <id>] ...`) and exits non-zero on any
# finding. This runner prints every check's output, writes a summary table to
# $GITHUB_STEP_SUMMARY when it's set, and exits 1 if any check failed.
#
# Copied verbatim into abp-central/fitness/ and abp-bootstrap/fitness/ (see lib.sh).
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=${1:-.}
# shellcheck source=lib.sh
. "$HERE/lib.sh"

if [ ! -d "$ROOT" ]; then
  echo "::error::fitness root '$ROOT' is not a directory"
  exit 1
fi

FAILED=0
ROWS=()
for check in "$HERE"/checks/*.sh; do
  [ -e "$check" ] || continue
  id=$(basename "$check" .sh)
  tenet=$(fitness_tenet_of "$check")
  OUT=$(bash "$check" "$ROOT" 2>&1)
  RC=$?
  [ -n "$OUT" ] && printf '%s\n' "$OUT"
  if [ "$RC" -eq 0 ]; then
    ROWS+=("| ${tenet:-?} | \`$id\` | ✅ pass | |")
  else
    FAILED=1
    COUNT=$(printf '%s\n' "$OUT" | grep -c '^::error' || true)
    ROWS+=("| ${tenet:-?} | \`$id\` | ❌ fail | ${COUNT} finding(s) |")
  fi
done

if [ "${#ROWS[@]}" -eq 0 ]; then
  echo "::error::no fitness checks found in $HERE/checks"
  FAILED=1
fi

SUMMARY=$(
  echo "## Fitness (framework tenets)"
  echo ""
  echo "| Tenet | Check | Result | Findings |"
  echo "|---|---|---|---|"
  for row in "${ROWS[@]}"; do echo "$row"; done
)
printf '%s\n' "$SUMMARY"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n' "$SUMMARY" >> "$GITHUB_STEP_SUMMARY"
fi

exit "$FAILED"
