#!/usr/bin/env bash
# fitness/lib.sh: shared helpers for the fitness checks (the framework tenets).
#
# This file is copied verbatim into abp-central/fitness/ and abp-bootstrap/fitness/,
# because each repo runs standalone. A coverage test in the platform's source tree
# fails if the two copies differ. Edit both.
#
# Sourced by run.sh and by every checks/*.sh. Requires: bash, jq, yq (mikefarah v4, for
# YAML only) and, for Terraform checks, hcl2json.

# Print one finding as a GitHub annotation and count it.
#   fitness_fail <tenet> <check-id> <file> <line> <message>
FITNESS_FINDINGS=0
fitness_fail() {
  local tenet=$1 id=$2 file=$3 line=$4 msg=$5
  printf '::error file=%s,line=%s::[%s %s] %s\n' "$file" "${line:-1}" "$tenet" "$id" "$msg"
  FITNESS_FINDINGS=$((FITNESS_FINDINGS + 1))
}

# Exit code for a check: 0 when it found nothing, 1 otherwise.
fitness_exit() {
  if [ "$FITNESS_FINDINGS" -eq 0 ]; then exit 0; fi
  exit 1
}

# Terraform files under a root, sorted, without provider caches.
#   fitness_tf_files <root>
fitness_tf_files() {
  find "$1" -name '*.tf' -not -path '*/.terraform/*' -print | LC_ALL=C sort
}

# Workflow files under a root (.github/workflows/*.yml|*.yaml), sorted.
#   fitness_workflow_files <root>
fitness_workflow_files() {
  local dir="$1/.github/workflows"
  [ -d "$dir" ] || return 0
  find "$dir" -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) -print | LC_ALL=C sort
}

# Parse a Terraform file to JSON with a real HCL parser (hcl2json, tmccombs/hcl2json).
#
# Not `yq -p hcl`: it merges repeated blocks of the same type into one object with
# duplicate keys (mikefarah/yq#2596), so four `condition` blocks come out as one and jq keeps
# only the last. That hides defects (a design-time probe found it). hcl2json keeps
# every block as an array element. Expressions that aren't literals come out as
# "${...}" strings.
#   fitness_hcl_json <file>
fitness_hcl_json() {
  hcl2json "$1"
}

# Line number of the first line containing a fixed string, or 1.
#   fitness_line_of <file> <fixed-string>
fitness_line_of() {
  local n
  n=$(grep -nF -- "$2" "$1" 2>/dev/null | head -n 1 | cut -d: -f1)
  printf '%s\n' "${n:-1}"
}

# Path of a file relative to the scanned root, for annotations.
#   fitness_rel <root> <file>
fitness_rel() {
  local root=${1%/}
  case "$2" in
    "$root"/*) printf '%s\n' "${2#"$root"/}" ;;
    *) printf '%s\n' "$2" ;;
  esac
}

# The tenet a check declares in its header line `# tenet: F6`.
#   fitness_tenet_of <check-file>
fitness_tenet_of() {
  sed -n 's/^# tenet: *\([A-Z][A-Z0-9]*\) *$/\1/p' "$1" | head -n 1
}
