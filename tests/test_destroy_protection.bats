#!/usr/bin/env bats
# test_destroy_protection.bats — Security tests for destroy-protection-check.sh
#
# Tests the destroy protection gate that blocks terraform apply when a
# github_repository resource has a delete action but lacks allow_destroy=true.
#
# Run: bats tests/test_destroy_protection.bats
# Requires: bats-core, jq

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.github/scripts" && pwd)/destroy-protection-check.sh"

setup() {
  STUB_DIR="$(mktemp -d)"
  PLAN_DIR="$(mktemp -d)"
  export PATH="${STUB_DIR}:${PATH}"
  export ORG="example-org"
  export GH_TOKEN="fake-token"
}

teardown() {
  rm -rf "${STUB_DIR}" "${PLAN_DIR}"
}

# Helper: write a plan JSON with a github_repository delete action
make_plan_with_destroy() {
  local repo_name="$1"
  local plan_file="${PLAN_DIR}/tfplan.json"
  cat > "${plan_file}" << EOF
{
  "resource_changes": [
    {
      "type": "github_repository",
      "name": "${repo_name}",
      "change": {
        "actions": ["delete"],
        "before": { "name": "${repo_name}" },
        "after": null
      }
    }
  ]
}
EOF
  echo "${plan_file}"
}

# Helper: write a plan JSON with no destroy actions
make_plan_no_destroy() {
  local plan_file="${PLAN_DIR}/tfplan.json"
  cat > "${plan_file}" << EOF
{
  "resource_changes": [
    {
      "type": "github_repository",
      "name": "terraform-aws-foo",
      "change": {
        "actions": ["update"],
        "before": { "name": "terraform-aws-foo" },
        "after": { "name": "terraform-aws-foo" }
      }
    }
  ]
}
EOF
  echo "${plan_file}"
}

# Helper: stub gh to return allow_destroy=true for a repo
# The real command uses --jq to filter, so stub returns the already-filtered value
stub_gh_allow_destroy_true() {
  cat > "${STUB_DIR}/gh" << 'EOF'
#!/usr/bin/env bash
echo "true"
EOF
  chmod +x "${STUB_DIR}/gh"
}

# Helper: stub gh to return no allow_destroy property (empty output)
stub_gh_allow_destroy_missing() {
  cat > "${STUB_DIR}/gh" << 'EOF'
#!/usr/bin/env bash
echo ""
EOF
  chmod +x "${STUB_DIR}/gh"
}

# ── PASS cases ───────────────────────────────────────────────────────────────

@test "TC-DATA-01: plan with no destroy actions passes without checking property" {
  # Threat: normal update plans should not be blocked or require allow_destroy
  local plan_file
  plan_file="$(make_plan_no_destroy)"
  export PLAN_JSON_FILE="${plan_file}"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "No repository destroy actions" ]]
}

@test "TC-DATA-01b: empty plan (no resource_changes key) passes" {
  # Terraform omits resource_changes when the plan has no changes (e.g. an empty root)
  echo '{"format_version":"1.2"}' > "${PLAN_DIR}/tfplan.json"
  export PLAN_JSON_FILE="${PLAN_DIR}/tfplan.json"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "No repository destroy actions" ]]
}

@test "TC-DATA-02: destroy with allow_destroy=true is permitted" {
  # Threat: intentional decommission with the property set should proceed
  local plan_file
  plan_file="$(make_plan_with_destroy "terraform-aws-foo")"
  stub_gh_allow_destroy_true "terraform-aws-foo"
  export PLAN_JSON_FILE="${plan_file}"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "ALLOWED" ]]
}

# ── BLOCK cases ───────────────────────────────────────────────────────────────

@test "TC-DATA-03: destroy without allow_destroy property is blocked" {
  # Threat: accidental or malicious destroy action in plan — must be blocked
  # unless the out-of-band allow_destroy custom property is set
  local plan_file
  plan_file="$(make_plan_with_destroy "terraform-aws-foo")"
  stub_gh_allow_destroy_missing
  export PLAN_JSON_FILE="${plan_file}"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "BLOCKED" ]]
  [[ "$output" =~ "ABORT" ]]
}

@test "TC-DATA-04: missing plan JSON file exits with error" {
  # Threat: misconfigured pipeline passes a non-existent plan file —
  # should fail loudly rather than silently allowing the apply
  export PLAN_JSON_FILE="/tmp/nonexistent-plan-${RANDOM}.json"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "not found" ]]
}
