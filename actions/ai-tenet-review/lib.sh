#!/usr/bin/env bash
# lib.sh: shared helpers for the tenet reviewer's scripts (sourced, not run).
#

die() { echo "::error::tenet-review: $1"; exit 1; }

# out KEY VALUE: a single-line step output (and an echo for the log). Values are code-made.
out() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; fi
  echo "$1=$2"
}

summary() { if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; fi; }

valid_repo() { [[ "${1:-}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; }
valid_number() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }
valid_branch() { [[ "${1:-}" =~ ^[A-Za-z0-9._/-]+$ ]] && [[ "$1" != *..* ]]; }
valid_dir() { [ -n "${1:-}" ] && [ -d "$1" ]; }

# The verdict labels, set by code only. vision:override is the override's own label.
# shellcheck disable=SC2034  # used by the scripts that source this file
VERDICT_LABELS="vision:aligned vision:conflicts vision:needs-decision"
# shellcheck disable=SC2034  # used by the scripts that source this file
OVERRIDE_LABEL="vision:override"
