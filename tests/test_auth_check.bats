#!/usr/bin/env bats
# test_auth_check.bats — Security tests for abp-central/actions/auth-check/auth-check.sh
#
# Tests the authorization gate used by both AI workflows. Validates that:
#   - Bot actors (login ending in [bot]) are always rejected, before any other check
#   - author_association never authorizes on its own: OWNER/MEMBER/COLLABORATOR
#     with read/triage/none permission are rejected
#   - The permission check accepts admin/maintain/write
#   - The permission check rejects read/none/empty permissions
#   - workflow_dispatch bypasses the check entirely
#
# Run: bats tests/test_auth_check.bats
# Requires: bats-core (brew install bats-core)

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/auth-check" && pwd)/auth-check.sh"

# ── Stub setup/teardown ──────────────────────────────────────────────────────

setup() {
  # Create a temp dir for the gh stub
  STUB_DIR="$(mktemp -d)"
  export PATH="${STUB_DIR}:${PATH}"
  # Default stub: gh returns empty (should cause rejection on fallback path)
  cat > "${STUB_DIR}/gh" << 'EOF'
#!/usr/bin/env bash
echo '""'
EOF
  chmod +x "${STUB_DIR}/gh"
}

teardown() {
  rm -rf "${STUB_DIR}"
}

# Helper: create a gh stub that returns a specific permission string
# Note: real 'gh api ... --jq .permission' returns bare string (no quotes)
stub_gh_permission() {
  local perm="$1"
  cat > "${STUB_DIR}/gh" << EOF
#!/usr/bin/env bash
echo "${perm}"
EOF
  chmod +x "${STUB_DIR}/gh"
}

# ── author_association never authorizes on its own ─────────────

# Helper: a gh stub whose API call fails.
stub_gh_fail() {
  printf '#!/usr/bin/env bash\nexit 1\n' > "${STUB_DIR}/gh"
  chmod +x "${STUB_DIR}/gh"
}

@test "TC-AUTH-01: OWNER association still needs a real permission (admin passes)" {
  stub_gh_permission "admin"
  export EVENT_NAME="issue_comment"
  export ACTOR="org-owner"
  export ASSOC="OWNER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Authorization passed via permission check (admin)" ]]
}

@test "TC-AUTH-02: MEMBER association with read permission is rejected" {
  # Threat: a read-level org member was admitted by the old fast path
  stub_gh_permission "read"
  export EVENT_NAME="issue_comment"
  export ACTOR="org-member"
  export ASSOC="MEMBER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed" ]]
}

@test "TC-AUTH-03: COLLABORATOR association with triage permission is rejected" {
  # Threat: a triage-level collaborator was admitted by the old fast path
  stub_gh_permission "triage"
  export EVENT_NAME="issue_comment"
  export ACTOR="invited-collab"
  export ASSOC="COLLABORATOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed" ]]
}

@test "TC-AUTH-03b: OWNER association with a failed permission lookup is rejected (fail closed)" {
  stub_gh_fail
  export EVENT_NAME="issue_comment"
  export ACTOR="org-owner"
  export ASSOC="OWNER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "permission=none" ]]
}

@test "TC-AUTH-03c: MEMBER association with write permission passes" {
  stub_gh_permission "write"
  export EVENT_NAME="issue_comment"
  export ACTOR="org-maintainer"
  export ASSOC="MEMBER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Authorization passed via permission check (write)" ]]
}

# ── Rejection tests (untrusted association, fallback rejects) ─────────────────

@test "TC-AUTH-04: CONTRIBUTOR with read permission is rejected" {
  # Threat: external contributor on a public repo cannot trigger AI workflows
  # even if they have read permission via the API
  stub_gh_permission "read"
  export EVENT_NAME="issue_comment"
  export ACTOR="external-user"
  export ASSOC="CONTRIBUTOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed" ]]
}

@test "TC-AUTH-05: NONE association with no API permission is rejected" {
  # Threat: anonymous or unknown actor cannot trigger AI workflows
  stub_gh_permission "none"
  export EVENT_NAME="issue_comment"
  export ACTOR="unknown-user"
  export ASSOC="NONE"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed" ]]
}

@test "TC-AUTH-06: CONTRIBUTOR with empty API response is rejected (fail-closed)" {
  # Threat: if the gh API call fails or returns empty, default to rejection
  stub_gh_permission ""
  export EVENT_NAME="issue_comment"
  export ACTOR="external-user"
  export ASSOC="CONTRIBUTOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed" ]]
}

# ── Fallback path tests (untrusted association but valid API permission) ───────

@test "TC-AUTH-07: CONTRIBUTOR with write permission is authorized (fallback path)" {
  # Threat: team-based org members may appear as CONTRIBUTOR on review comment
  # events — the API fallback must correctly elevate them
  stub_gh_permission "write"
  export EVENT_NAME="pull_request_review_comment"
  export ACTOR="team-member-appearing-as-contributor"
  export ASSOC="CONTRIBUTOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Authorization passed via permission check (write)" ]]
}

@test "TC-AUTH-08: CONTRIBUTOR with admin permission is authorized (fallback path)" {
  # Threat: org admin appearing as CONTRIBUTOR on review comment event
  stub_gh_permission "admin"
  export EVENT_NAME="pull_request_review_comment"
  export ACTOR="org-admin-appearing-as-contributor"
  export ASSOC="CONTRIBUTOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Authorization passed via permission check (admin)" ]]
}

# ── workflow_dispatch bypass ──────────────────────────────────────────────────

@test "TC-AUTH-09: workflow_dispatch skips authorization check entirely" {
  # Threat: verify workflow_dispatch (GitHub UI dispatch) is always allowed
  # without reaching the gh API — it's already authorized by GitHub's own gate
  export EVENT_NAME="workflow_dispatch"
  export ACTOR="anyone"
  export ASSOC="NONE"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "workflow_dispatch — authorization check skipped" ]]
}

# ── Bot actors are always rejected ────────────────────────────────────────────

# Helper: gh stub that returns a permission AND records that it was called, so a
# test can prove the bot check fires before the API fallback.
stub_gh_permission_recording() {
  local perm="$1"
  cat > "${STUB_DIR}/gh" << EOF
#!/usr/bin/env bash
touch "${STUB_DIR}/gh-called"
echo "${perm}"
EOF
  chmod +x "${STUB_DIR}/gh"
}

@test "TC-AUTH-10: bot actor with MEMBER association is rejected" {
  # Threat: a leaked App key posts /claude as the App's bot; a comment made with
  # an App token triggers workflows. A trusted association must not let it through.
  stub_gh_permission_recording "admin"
  export EVENT_NAME="issue_comment"
  export ACTOR="example-claude-app[bot]"
  export ASSOC="MEMBER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "Authorization failed. example-claude-app[bot] is a bot account" ]]
  [ ! -e "${STUB_DIR}/gh-called" ]
}

@test "TC-AUTH-11: bot actor with OWNER association is rejected" {
  # Threat: same as TC-AUTH-10, with the highest trusted association
  stub_gh_permission_recording "admin"
  export EVENT_NAME="issue_comment"
  export ACTOR="example-claude-app[bot]"
  export ASSOC="OWNER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "is a bot account" ]]
  [ ! -e "${STUB_DIR}/gh-called" ]
}

@test "TC-AUTH-12: bot actor is rejected even if the permission API would return write" {
  # Threat: the fallback path must not elevate a bot either
  stub_gh_permission_recording "write"
  export EVENT_NAME="pull_request_review_comment"
  export ACTOR="example-other-app[bot]"
  export ASSOC="CONTRIBUTOR"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "is a bot account" ]]
  [ ! -e "${STUB_DIR}/gh-called" ]
}

@test "TC-AUTH-13: bot actor is rejected even if the permission API would return admin" {
  # Threat: same as TC-AUTH-12, with admin permission and NONE association
  stub_gh_permission_recording "admin"
  export EVENT_NAME="issue_comment"
  export ACTOR="example-other-app[bot]"
  export ASSOC="NONE"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "is a bot account" ]]
  [ ! -e "${STUB_DIR}/gh-called" ]
}

@test "TC-AUTH-14: human login containing 'bot' (no [bot] suffix) still passes" {
  # Regression: the bot check matches only the [bot] suffix, not the word "bot"
  stub_gh_permission "write"
  export EVENT_NAME="issue_comment"
  export ACTOR="robot-builder"
  export ASSOC="MEMBER"
  export REPO="example-org/terraform-aws-foo"
  export GH_TOKEN="fake-token"

  run bash "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Authorization passed via permission check (write)" ]]
}
