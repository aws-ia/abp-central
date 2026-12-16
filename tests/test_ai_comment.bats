#!/usr/bin/env bats
# test_ai_comment.bats — tests for abp-central/actions/ai-comment/ai-comment.sh
#
# What gets posted is decided by code:
#   tool check fails  -> fixed "withheld" notice, exit 1, no model text
#   status != pass    -> fixed "did not complete" notice, no model text
#   otherwise         -> fixed header + the cleaned result text
# DRY_RUN_FILE captures the body; a gh stub proves the real path posts exactly once, to the
# right endpoint, with the cleaned body.
#
# Run: bats tests/test_ai_comment.bats

ACTION_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/ai-comment" && pwd)"
ZWSP=$'​'

setup() {
  export ACTION_PATH="$ACTION_DIR" REPO="aws-ia/terraform-aws-demo" NUMBER=12 KIND=review
  export RUN_URL="https://github.com/aws-ia/terraform-aws-demo/actions/runs/1"
  export STATUS=pass GH_TOKEN=dummy
  export DRY_RUN_FILE="${BATS_TEST_TMPDIR}/body.md"
  export EXECUTION_FILE="${BATS_TEST_TMPDIR}/exec.json"
  STUB_DIR="${BATS_TEST_TMPDIR}/stub"; mkdir -p "$STUB_DIR"
  export PATH="${STUB_DIR}:${PATH}" GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls.log"
  : > "$GH_CALLS"
  cat > "${STUB_DIR}/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
cat > "${GH_CALLS}.stdin"
echo '{}'
EOF
  chmod +x "${STUB_DIR}/gh"
}

# exec_with TOOLS_JSON RESULT_TEXT
exec_with() {
  jq -n --argjson t "$1" --arg r "$2" '[
    {type: "system", subtype: "init", tools: $t, mcp_servers: []},
    {type: "result", subtype: "success", is_error: false, result: $r, permission_denials: []}
  ]' > "$EXECUTION_FILE"
}

@test "TC-POST-01: a passing run posts the fixed header plus the cleaned text" {
  exec_with '["Read","Grep","Glob"]' 'Looks fine. Ping @maintainer. Key AKIAABCDEFGHIJKLMNOP.'
  run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  head -1 "$DRY_RUN_FILE" | grep -qx '### 🤖 ABP AI review (advisory) · \[run\](https://github.com/aws-ia/terraform-aws-demo/actions/runs/1)'
  grep -q "Ping @${ZWSP}maintainer" "$DRY_RUN_FILE"
  grep -q '\[redacted:aws-access-token\]' "$DRY_RUN_FILE"
  if grep -q 'AKIAABCDEFGHIJKLMNOP' "$DRY_RUN_FILE"; then return 1; fi
  [[ "$output" == *"Output cleaning: mentions neutralised 1, redactions 1, truncated no"* ]] || false
}

@test "TC-POST-02: if the tool check fails, the withheld notice is posted, no model text, exit 1" {
  exec_with '["Read","Bash"]' 'SECRET MODEL TEXT'
  run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 1 ]
  grep -q 'Output withheld' "$DRY_RUN_FILE"
  if grep -q 'SECRET MODEL TEXT' "$DRY_RUN_FILE"; then return 1; fi
}

@test "TC-POST-03: if the honest status is fail, the did-not-complete notice is posted, no model text" {
  exec_with '["Read"]' 'PARTIAL MODEL TEXT'
  STATUS=fail run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  grep -q 'did not complete' "$DRY_RUN_FILE"
  if grep -q 'PARTIAL MODEL TEXT' "$DRY_RUN_FILE"; then return 1; fi
}

@test "TC-POST-04: a missing execution file on a 'pass' status withholds the output (fail closed)" {
  rm -f "$EXECUTION_FILE"
  run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 1 ]
  grep -q 'Output withheld' "$DRY_RUN_FILE"
}

@test "TC-POST-10: a failed run with no init message (Claude never started) says 'did not complete', and fails" {
  rm -f "$EXECUTION_FILE"
  STATUS=fail run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 1 ]
  grep -q 'did not complete' "$DRY_RUN_FILE"
  if grep -q 'Output withheld' "$DRY_RUN_FILE"; then return 1; fi
}

@test "TC-POST-05: the header never contains an @mention or the actor's name" {
  exec_with '["Read"]' 'ok'
  GITHUB_ACTOR=some-actor run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  if head -1 "$DRY_RUN_FILE" | grep -q '@\|some-actor'; then return 1; fi
}

@test "TC-POST-06: triage uses the triage header" {
  exec_with '["Read"]' 'Classification: bug'
  KIND=triage run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  head -1 "$DRY_RUN_FILE" | grep -q '^### 🤖 ABP issue triage (advisory)'
}

@test "TC-POST-07: invalid repo, number or kind is rejected before anything is posted" {
  exec_with '["Read"]' 'ok'
  REPO='x/y; rm' run bash "$ACTION_DIR/ai-comment.sh"; [ "$status" -eq 1 ]
  NUMBER='12/../13' run bash "$ACTION_DIR/ai-comment.sh"; [ "$status" -eq 1 ]
  KIND=fix run bash "$ACTION_DIR/ai-comment.sh"; [ "$status" -eq 1 ]
  [ ! -e "$DRY_RUN_FILE" ]
}

@test "TC-POST-08: the real path posts exactly once, to the issue-comments endpoint, with the cleaned body" {
  exec_with '["Read","Grep","Glob"]' 'Ping @maintainer.'
  DRY_RUN_FILE="" run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$GH_CALLS" | tr -d ' ')" -eq 1 ]
  grep -qx 'api --method POST repos/aws-ia/terraform-aws-demo/issues/12/comments --input -' "$GH_CALLS"
  jq -r '.body' "${GH_CALLS}.stdin" | grep -q "Ping @${ZWSP}maintainer."
}

@test "TC-POST-09: an empty result text posts the fixed no-text notice" {
  exec_with '["Read"]' ''
  run bash "$ACTION_DIR/ai-comment.sh"
  [ "$status" -eq 0 ]
  grep -q 'produced no text' "$DRY_RUN_FILE"
}
