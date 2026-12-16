#!/usr/bin/env bash
# destroy-protection-check.sh — Guard against accidental GitHub repo destruction.
#
# Reads a Terraform plan JSON file, finds any github_repository resources with
# a delete action, and checks each one for allow_destroy=true custom property.
# Exits 1 (blocking the apply) if any repo is missing the property.
#
# Tests: abp-central/tests/test_destroy_protection.bats — re-run after any change to this file.
#
# Required env vars:
#   PLAN_JSON_FILE  — path to the tfplan.json file (terraform show -json tfplan)
#   ORG             — GitHub org name (e.g. example-org)
#   GH_TOKEN        — App token with repository_custom_properties:read permission

set -euo pipefail

PLAN_JSON_FILE="${PLAN_JSON_FILE:-tfplan.json}"
ORG="${ORG:-}"

if [ ! -f "${PLAN_JSON_FILE}" ]; then
  echo "::error::Plan JSON file not found: ${PLAN_JSON_FILE}"
  exit 1
fi

# Find any github_repository resources with a delete action in the plan.
DESTROYS=$(jq -r '
  (.resource_changes // [])[]
  | select(.type == "github_repository")
  | select(.change.actions | contains(["delete"]))
  | .change.before.name
' "${PLAN_JSON_FILE}")

if [ -z "$DESTROYS" ]; then
  echo "No repository destroy actions in plan. ✅"
  exit 0
fi

echo "::warning::Plan contains destroy actions for repositories. Checking allow_destroy property..."

BLOCKED=""
while IFS= read -r repo_name; do
  [ -z "$repo_name" ] && continue
  ALLOW=$(gh api "/repos/${ORG}/${repo_name}/properties/values" \
    --jq '.[] | select(.property_name=="allow_destroy") | .value' 2>/dev/null || echo "")
  if [ "$ALLOW" != "true" ]; then
    BLOCKED="${BLOCKED}${repo_name}\n"
    echo "::error::BLOCKED: ${repo_name} does not have allow_destroy=true"
  else
    echo "::notice::ALLOWED: ${repo_name} has allow_destroy=true — destroy will proceed"
  fi
done <<< "$DESTROYS"

if [ -n "$BLOCKED" ]; then
  echo "::error::ABORT: One or more repositories are missing allow_destroy=true."
  echo "::error::Set the property manually before merging: gh api -X PATCH /repos/${ORG}/<repo>/properties/values ..."
  exit 1
fi

echo "All destroy targets have allow_destroy=true. ✅"
exit 0
