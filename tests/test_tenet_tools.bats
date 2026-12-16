#!/usr/bin/env bats
# test_tenet_tools.bats: the tenet reviewer is tool-less by construction and proves it per run
#: check-converse.sh at run time, the ai-comment
# tenet paths, and the workflow's least privilege (static, yq).
#
# Run: bats tests/test_tenet_tools.bats   (needs jq, yq)

load tenet_helpers

CHECK="${CMT_DIR}/check-converse.sh"

setup() {
  tenet_setup
  REQ="${BATS_TEST_TMPDIR}/request.json"
  RESP="${BATS_TEST_TMPDIR}/response.json"
  jq -n '{modelId: "us.anthropic.claude-sonnet-4-6", system: [{text: "s"}],
          messages: [{role: "user", content: [{text: "t"}, {guardContent: {text: {text: "u"}}}]}],
          inferenceConfig: {maxTokens: 1024},
          guardrailConfig: {guardrailIdentifier: "abc123", guardrailVersion: "1", trace: "disabled"}}' > "$REQ"
  jq -n '{output: {message: {role: "assistant", content: [{text: "{}"}]}}, stopReason: "end_turn"}' > "$RESP"
}

mut_req() { jq "$1" "$REQ" > "$REQ.m" && mv "$REQ.m" "$REQ"; }
mut_resp() { jq "$1" "$RESP" > "$RESP.m" && mv "$RESP.m" "$RESP"; }

# ── Run time: check-converse.sh ──────────────────────────────────────────────────────────────

@test "TC-TENET-T-01: check-converse passes a tool-less, guarded request and its response" {
  run bash "$CHECK" "$REQ" "$RESP"
  [ "$status" -eq 0 ]
  has "$output" "Model tools this run: none"
}

@test "TC-TENET-T-02: fails closed on a toolConfig in the request" {
  mut_req '.toolConfig = {tools: [{toolSpec: {name: "bash", inputSchema: {json: {}}}}]}'
  run bash "$CHECK" "$REQ" "$RESP"
  [ "$status" -ne 0 ]
  has "$output" "keys outside the allowed set: toolConfig"
}

@test "TC-TENET-T-03: fails closed on any other extra request key" {
  mut_req '.additionalModelRequestFields = {x: 1}'
  run bash "$CHECK" "$REQ" "$RESP"
  [ "$status" -ne 0 ]
  mut_req 'del(.additionalModelRequestFields) | .promptVariables = {}'
  run bash "$CHECK" "$REQ" "$RESP"
  [ "$status" -ne 0 ]
}

@test "TC-TENET-T-04: fails closed without the guardrail (missing, or an empty identifier or version)" {
  cp "$REQ" "$REQ.orig"
  mut_req 'del(.guardrailConfig)'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]; has "$output" "no guardrail"
  cp "$REQ.orig" "$REQ"; mut_req '.guardrailConfig.guardrailIdentifier = ""'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]
  cp "$REQ.orig" "$REQ"; mut_req 'del(.guardrailConfig.guardrailVersion)'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]
}

@test "TC-TENET-T-05: fails closed on tool blocks in the request's messages" {
  mut_req '.messages[0].content += [{toolResult: {toolUseId: "x", content: [{text: "y"}]}}]'
  run bash "$CHECK" "$REQ" "$RESP"
  [ "$status" -ne 0 ]
  has "$output" "tool blocks"
}

@test "TC-TENET-T-06: fails closed on a toolUse in the response, or an unexpected stopReason" {
  cp "$RESP" "$RESP.orig"
  mut_resp '.output.message.content += [{toolUse: {toolUseId: "x", name: "bash", input: {}}}]'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]; has "$output" "toolUse"
  cp "$RESP.orig" "$RESP"; mut_resp '.stopReason = "tool_use"'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]; has "$output" "unexpected stopReason"
  cp "$RESP.orig" "$RESP"; mut_resp 'del(.stopReason)'
  run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -ne 0 ]
  for s in max_tokens guardrail_intervened; do
    cp "$RESP.orig" "$RESP"; mut_resp ".stopReason = \"$s\""
    run bash "$CHECK" "$REQ" "$RESP"; [ "$status" -eq 0 ]
  done
}

@test "TC-TENET-T-07: fails closed with no request, an unreadable request, or a named but missing response" {
  run bash "$CHECK" ""; [ "$status" -ne 0 ]
  echo 'not json' > "$REQ"
  run bash "$CHECK" "$REQ"; [ "$status" -ne 0 ]
  echo '[]' > "$REQ"
  run bash "$CHECK" "$REQ"; [ "$status" -ne 0 ]
  setup
  run bash "$CHECK" "$REQ" "${BATS_TEST_TMPDIR}/nope.json"; [ "$status" -ne 0 ]
}

@test "TC-TENET-T-08: the real build-request.sh output passes the check (no drift between the two)" {
  step fetch DEFAULT_BRANCH=main > /dev/null
  step request PROMPT="$(printf 'task\n\n<untrusted-%s kind="issue-title">\nx\n</untrusted-%s>\n\nReminder.' "$ABP_TEST_NONCE" "$ABP_TEST_NONCE")" NONCE="$ABP_TEST_NONCE" \
    MODEL=us.anthropic.claude-sonnet-4-6 GUARDRAIL_ID=abc123 GUARDRAIL_VERSION=2 > /dev/null
  run bash "$CHECK" "$RUNNER_TEMP/abp-tenet-review/request.json"
  [ "$status" -eq 0 ]
}

@test "TC-TENET-T-09: build-request refuses a missing or malformed guardrail, model or nonce" {
  step fetch DEFAULT_BRANCH=main > /dev/null
  base=(PROMPT="$(printf 'task\n\n<untrusted-%s kind="issue-title">\nx\n</untrusted-%s>\n\nReminder.' "$ABP_TEST_NONCE" "$ABP_TEST_NONCE")" NONCE="$ABP_TEST_NONCE" MODEL=us.anthropic.claude-sonnet-4-6 GUARDRAIL_ID=abc123 GUARDRAIL_VERSION=1)
  run step request "${base[@]}"; [ "$status" -eq 0 ]
  run step request "${base[@]}" GUARDRAIL_ID=""; [ "$status" -ne 0 ]
  run step request "${base[@]}" GUARDRAIL_ID='abc"}, "toolConfig": {'; [ "$status" -ne 0 ]
  run step request "${base[@]}" GUARDRAIL_VERSION=latest; [ "$status" -ne 0 ]
  run step request "${base[@]}" MODEL='x --tool-config'; [ "$status" -ne 0 ]
  run step request "${base[@]}" NONCE=short; [ "$status" -ne 0 ]
}

# ── ai-comment, tenet kinds ──────────────────────────────────────────────────────────────────

@test "TC-TENET-T-10: a failed tool check withholds the body: fixed notice, exit 1" {
  mut_req '.toolConfig = {tools: []}'
  echo "PLANTED-MODEL-TEXT" > "${BATS_TEST_TMPDIR}/body.md"
  run post_comment tenet pass NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="$REQ" RESPONSE_FILE="$RESP"
  [ "$status" -ne 0 ]
  has "$(posted)" "⚠️ Output withheld"
  lacks "$(posted)" "PLANTED-MODEL-TEXT"
}

@test "TC-TENET-T-11: status fail posts the fixed did-not-complete notice, never the body" {
  echo "PLANTED-MODEL-TEXT" > "${BATS_TEST_TMPDIR}/body.md"
  run post_comment tenet fail NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="$REQ"
  [ "$status" -eq 0 ]
  has "$(posted)" "❌ The tenet review did not complete"
  lacks "$(posted)" "PLANTED-MODEL-TEXT"
}

@test "TC-TENET-T-12: an override is always a notice, and a tenet body is required" {
  echo "x" > "${BATS_TEST_TMPDIR}/body.md"
  run post_comment tenet-override pass NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md"
  [ "$status" -ne 0 ]
  run post_comment tenet pass NUMBER=3 BODY_FILE="" REQUEST_FILE="$REQ" RESPONSE_FILE="$RESP"
  [ "$status" -ne 0 ]
  run post_comment tenet maybe NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md"
  [ "$status" -ne 0 ]
  [ ! -f "$FIX/posted-1.json" ]
}

@test "TC-TENET-T-13: the review and triage paths are unchanged: a tenet input can't reach them" {
  run post_comment review pass NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/x" REQUEST_FILE="$REQ"
  # No execution file: the claude-code-action path fails its tool check and withholds, as before.
  has "$(posted)" "did not match the read-only allowlist"
}

# ── Static: the workflow's least privilege ──────────────────────────────────────────────────

@test "TC-TENET-T-14: permissions {} at the top; review id-token+contents read; others contents read" {
  [ "$(yq -o=json '.permissions' "$TENET_WF" | jq -c .)" = '{}' ]
  [ "$(yq -o=json '.jobs.review.permissions' "$TENET_WF" | jq -c .)" = '{"id-token":"write","contents":"read"}' ]
  [ "$(yq -o=json '.jobs.override.permissions' "$TENET_WF" | jq -c .)" = '{"contents":"read"}' ]
  [ "$(yq '[.jobs.override.steps[] | select((.uses // "") | test("configure-aws-credentials"))] | length' "$TENET_WF")" -eq 0 ]
}

@test "TC-TENET-T-15: the App tokens are repo-scoped with exactly the comment and label scopes" {
  [ "$(yq '[.jobs[].steps[] | select((.uses // "") | test("create-github-app-token"))] | length' "$TENET_WF")" -eq 2 ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "app-token") | .with.repositories' "$TENET_WF")" = '${{ github.event.repository.name }}' ]
  [ "$(yq -o=json '.jobs.review.steps[] | select(.id == "app-token") | .with | with_entries(select(.key | test("^permission-")))' "$TENET_WF" | jq -c .)" \
    = '{"permission-contents":"read","permission-issues":"write","permission-pull-requests":"write"}' ]
  [ "$(yq -o=json '.jobs.override.steps[] | select(.id == "app-token") | .with | with_entries(select(.key | test("^permission-")))' "$TENET_WF" | jq -c .)" \
    = '{"permission-issues":"write","permission-pull-requests":"write"}' ]
}

@test "TC-TENET-T-16: the App token never reaches the request, call, validate or render steps" {
  for s in request call validate render; do
    [ "$(yq "[.jobs.review.steps[] | select(.with.step == \"$s\")] | length" "$TENET_WF")" -ge 1 ] || { echo "no $s step"; return 1; }
    [ "$(yq "[.jobs.review.steps[] | select(.with.step == \"$s\") | .with | has(\"token\")] | any" "$TENET_WF")" = "false" ] || { echo "token on $s"; return 1; }
  done
  # And both model steps (the call and its one retry) are given only their step name and region.
  [ "$(yq -o=json '[.jobs.review.steps[] | select(.with.step == "call") | .id]' "$TENET_WF" | jq -c .)" = '["call","retry"]' ]
  [ "$(yq -o=json '[.jobs.review.steps[] | select(.with.step == "call") | .with | keys]' "$TENET_WF" | jq -c .)" = '[["step","aws-region"],["step","aws-region"]]' ]
}

@test "TC-TENET-T-25: every steps.<id>.outputs.<key> the workflow reads from its own actions is declared by that action" {
  # A composite action exposes only the outputs it declares: an undeclared one is always empty
  # in the workflow, whatever the script writes (this hid the retry flag once).
  WF_JSON=$(yq -o=json '.' "$TENET_WF")
  BAD=""
  while IFS=' ' read -r id key; do
    uses=$(jq -r --arg id "$id" '[.jobs[].steps[] | select(.id == $id) | .uses] | first // ""' <<<"$WF_JSON")
    case "$uses" in aws-ia/abp-central/actions/*@v1) ;; *) continue ;; esac
    a="${uses#aws-ia/abp-central/}"; a="${a%@v1}"
    [ "$(yq ".outputs | has(\"$key\")" "$TR_DIR/../../$a/action.yml")" = "true" ] || BAD="$BAD ${id}.${key}(${a})"
  done < <(grep -oE 'steps\.[a-z0-9_-]+\.outputs\.[A-Za-z0-9_-]+' "$TENET_WF" | sort -u | sed -E 's/steps\.([^.]+)\.outputs\.(.*)/\1 \2/')
  [ -z "$BAD" ] || { echo "undeclared outputs:$BAD"; return 1; }
}

@test "TC-TENET-T-24: the retry runs only on validate's retry flag, once, and its verdict is the one rendered" {
  [ "$(yq '.jobs.review.steps[] | select(.id == "retry") | .if' "$TENET_WF")" = "steps.validate.outputs.retry == 'true'" ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "revalidate") | .if' "$TENET_WF")" = "steps.retry.outcome == 'success'" ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "revalidate") | .with.step' "$TENET_WF")" = "validate" ]
  # Order: call, validate, retry, revalidate, render.
  [ "$(yq -o=json '[.jobs.review.steps[].id | select(. == "call" or . == "validate" or . == "retry" or . == "revalidate" or . == "render")]' "$TENET_WF" | jq -c .)" \
    = '["call","validate","retry","revalidate","render"]' ]
  # Nothing renders the first, rejected answer once a retry is asked for.
  RIF=$(yq '.jobs.review.steps[] | select(.id == "render") | .if' "$TENET_WF")
  has "$RIF" "(steps.validate.outcome == 'success' && steps.validate.outputs.retry != 'true')"
  has "$RIF" "steps.revalidate.outcome == 'success'"
  [ "$(yq '.jobs.review.steps[] | select(.id == "render") | .with.outcome' "$TENET_WF")" \
    = '${{ steps.revalidate.outputs.outcome || steps.validate.outputs.outcome || steps.tenets.outputs.tenets_state }}' ]
  # A failed retry posts the fixed notice, without a response file.
  has "$(yq '.jobs.review.steps[] | select(.id == "post") | .with."response-file"' "$TENET_WF")" "steps.retry.outcome != 'failure'"
  [ "$(yq '.jobs.review.steps[] | select(.id == "set-result") | .env.OUTCOME' "$TENET_WF")" \
    = '${{ steps.revalidate.outputs.outcome || steps.validate.outputs.outcome }}' ]
  # Exactly one retry step: no loop.
  [ "$(yq '[.jobs.review.steps[] | select(.with.step == "call")] | length' "$TENET_WF")" -eq 2 ]
}

@test "TC-TENET-T-17: no tools anywhere: no toolConfig/--tool-config in the request path, no claude-code-action" {
  # Code forms only (a key or the CLI flag), on non-comment lines; "no toolConfig" prose is fine.
  HITS=$(grep -hvE '^[[:space:]]*#' "$TENET_WF" "$TR_DIR/build-request.sh" "$TR_DIR/call-model.sh" "$TR_DIR/dispatch.sh" \
    | grep -E "toolConfig[\"']?[[:space:]]*:|--tool-config" || true)
  [ -z "$HITS" ] || { echo "tool config found: $HITS"; return 1; }
  [ "$(yq '[.jobs[].steps[] | select((.uses // "") | test("claude-code-action"))] | length' "$TENET_WF")" -eq 0 ]
  grep -q -- '--cli-input-json "file://${OUT_DIR}/request.json"' "$TR_DIR/call-model.sh"
}

@test "TC-TENET-T-18: the guardrail comes from the secrets, on every request" {
  [ "$(yq '.jobs.review.steps[] | select(.with.step == "request") | .with."guardrail-id"' "$TENET_WF")" = '${{ secrets.BEDROCK_GUARDRAIL_ID }}' ]
  [ "$(yq '.jobs.review.steps[] | select(.with.step == "request") | .with."guardrail-version"' "$TENET_WF")" = "\${{ secrets.BEDROCK_GUARDRAIL_VERSION || '1' }}" ]
  grep -q 'guardrailConfig: {guardrailIdentifier: \$gid, guardrailVersion: \$gver' "$TR_DIR/build-request.sh"
}

@test "TC-TENET-T-19: reuse: ai-context (kind tenet) feeds the request; ai-comment (kind tenet) posts" {
  [ "$(yq '.jobs.review.steps[] | select(.id == "ctx") | .uses' "$TENET_WF")" = 'aws-ia/abp-central/actions/ai-context@v1' ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "ctx") | .with.kind' "$TENET_WF")" = 'tenet' ]
  [ "$(yq '.jobs.review.steps[] | select(.with.step == "request") | .with.prompt' "$TENET_WF")" = '${{ steps.ctx.outputs.prompt }}' ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "post") | .uses' "$TENET_WF")" = 'aws-ia/abp-central/actions/ai-comment@v1' ]
  [ "$(yq '.jobs.review.steps[] | select(.id == "post") | .with.kind' "$TENET_WF")" = 'tenet' ]
  has "$(yq '.jobs.review.steps[] | select(.id == "post") | .with."request-file"' "$TENET_WF")" "abp-tenet-review/request.json"
  # The label is set only after the comment is posted, and only for a validated verdict.
  [ "$(yq '.jobs.review.steps[] | select(.with.step == "label") | .if' "$TENET_WF")" = "steps.post.outcome == 'success' && steps.render.outputs.status == 'pass'" ]
}

@test "TC-TENET-T-21: any failed step after the actor check gets the fixed notice" {
  IF=$(yq '.jobs.review.steps[] | select(.id == "post") | .if' "$TENET_WF")
  for s in tenets pr ctx request aws call validate retry revalidate render; do
    has "$IF" "steps.${s}.outcome == 'failure'" || return 1
  done
  [ "$(yq '.jobs.review.steps[] | select(.uses // "" | test("configure-aws-credentials")) | .id' "$TENET_WF")" = "aws" ]
}

@test "TC-TENET-T-22: concurrency is per job, after routing, keyed by issue and actor" {
  [ "$(yq 'has("concurrency")' "$TENET_WF")" = "false" ]
  has "$(yq '.jobs.review.concurrency.group' "$TENET_WF")" '${{ needs.route.outputs.actor }}'
  has "$(yq '.jobs.override.concurrency.group' "$TENET_WF")" '${{ needs.route.outputs.actor }}'
  [ "$(yq '.jobs.review.concurrency.group' "$TENET_WF")" != "$(yq '.jobs.override.concurrency.group' "$TENET_WF")" ]
}

@test "TC-TENET-T-23: a tenet verdict without its Converse files is refused, nothing posted" {
  echo "x" > "${BATS_TEST_TMPDIR}/body.md"
  run post_comment tenet pass NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="" RESPONSE_FILE=""
  [ "$status" -ne 0 ]
  run post_comment tenet pass NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="$REQ" RESPONSE_FILE=""
  [ "$status" -ne 0 ]
  run post_comment tenet notice NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="" RESPONSE_FILE="$RESP"
  [ "$status" -ne 0 ]
  [ ! -f "$FIX/posted-1.json" ]
  run post_comment tenet notice NUMBER=3 BODY_FILE="${BATS_TEST_TMPDIR}/body.md" REQUEST_FILE="" RESPONSE_FILE=""
  [ "$status" -eq 0 ]
}

@test "TC-TENET-T-20: no \${{ }} inside any run: block of the workflow or the action (F3)" {
  [ "$(yq '[.jobs[].steps[] | select(has("run")) | .run | select(test("\\$\\{\\{"))] | length' "$TENET_WF")" -eq 0 ]
  [ "$(yq '[.runs.steps[] | select(has("run")) | .run | select(test("\\$\\{\\{"))] | length' "$TR_DIR/action.yml")" -eq 0 ]
}
