#!/usr/bin/env bats
# test_tenet_verdict.bats: the verdict validator and the comment renderer
# (actions/ai-tenet-review/validate-verdict.sh, render-comment.sh).
#
# Every rule has a planted failure: an unknown verdict, a tenet ID not in the file, a fake quote,
# a quote from a tenet that isn't cited, and the shape and size rules. A failed validation must
# give `invalid` and the fixed notice, never a verdict.
#
# Run: bats tests/test_tenet_verdict.bats   (needs jq, perl)

load tenet_helpers

setup() {
  tenet_setup
  step fetch DEFAULT_BRANCH=main > /dev/null
  W="$RUNNER_TEMP/abp-tenet-review"
}

M1_QUOTE='A new feature fits that shape: a handler under `lambda/`, not a new runtime or a container image.'
M2_QUOTE='the EventBridge handler checks the `x-tfc-task-signature` header with `hmac.compare_digest`'

# check TEXT [STOP]: validate a model answer; sets OUTCOME and WHY.
check() {
  answer "$1" "${2:-end_turn}"
  cp "$FIX/response.json" "$W/response.json"
  step validate > /dev/null
  OUTCOME=$(get validate outcome)
  WHY=$(get validate invalid_reason)
}
expect_invalid() { [ "$OUTCOME" = "invalid" ] || { echo "outcome=$OUTCOME"; return 1; }; [ "$WHY" = "$1" ] || { echo "reason=$WHY, want $1"; return 1; }; [ ! -f "$W/verdict.json" ]; }

@test "TC-TENET-V-01: a valid conflicts verdict passes, with the tenet's ID and title from the file" {
  check "$(verdict_json conflicts M1 "$M1_QUOTE" "Container images break M1.")"
  [ "$OUTCOME" = "verdict" ]
  [ "$(get validate verdict)" = "conflicts" ]
  [ "$(jq -c '.tenets' "$W/verdict.json")" = '[{"id":"M1","title":"The analyzer runs as Python Lambda functions, packaged as zip archives"}]' ]
  [ "$(jq -r '.injection_attempt' "$W/verdict.json")" = "false" ]
}

@test "TC-TENET-V-02: a quote that differs only in formatting passes, and the FILE's text is shown" {
  check "$(verdict_json conflicts M1 "a new feature fits that shape:   a handler under lambda/, NOT a new runtime or a container image" "x")"
  [ "$OUTCOME" = "verdict" ]
  [ "$(jq -r '.quote' "$W/verdict.json")" = 'A new feature fits that shape: a handler under `lambda/`, not a new runtime or a container image' ]
}

@test "TC-TENET-V-03: planted unknown verdict -> invalid (verdict)" {
  check "$(verdict_json maybe M1 "$M1_QUOTE" "x")"
  expect_invalid verdict
}

@test "TC-TENET-V-04: verdict is case-sensitive: Conflicts -> invalid (verdict)" {
  check "$(verdict_json Conflicts M1 "$M1_QUOTE" "x")"
  expect_invalid verdict
}

@test "TC-TENET-V-05: planted tenet ID not in TENETS.md -> invalid (tenet-id)" {
  check "$(verdict_json conflicts M9 "$M1_QUOTE" "x")"
  expect_invalid tenet-id
}

@test "TC-TENET-V-06: a duplicate tenet ID -> invalid (tenet-id)" {
  check "$(verdict_json conflicts M1,M1 "$M1_QUOTE" "x")"
  expect_invalid tenet-id
}

@test "TC-TENET-V-07: planted fake quote -> invalid (quote)" {
  check "$(verdict_json conflicts M1 "Container images are the preferred packaging for this module." "x")"
  expect_invalid quote
}

@test "TC-TENET-V-08: a real quote from a tenet that isn't cited -> invalid (quote)" {
  check "$(verdict_json conflicts M1 "$M2_QUOTE" "x")"
  expect_invalid quote
}

@test "TC-TENET-V-09: the same quote passes when its tenet is cited" {
  check "$(verdict_json conflicts M1,M2 "$M2_QUOTE" "x")"
  [ "$OUTCOME" = "verdict" ]
}

@test "TC-TENET-V-10: a quote under 20 characters -> invalid (quote)" {
  check "$(verdict_json conflicts M1 "zip archives" "x")"
  expect_invalid quote
}

@test "TC-TENET-V-11: a quote with no tenet cited -> invalid (quote)" {
  check "$(verdict_json aligned "" "$M1_QUOTE" "x")"
  expect_invalid quote
}

@test "TC-TENET-V-12: conflicts without a tenet, or without a quote -> invalid (conflicts)" {
  check "$(verdict_json conflicts "" "" "x")"
  expect_invalid conflicts
  check "$(verdict_json conflicts M1 "" "x")"
  expect_invalid conflicts
}

@test "TC-TENET-V-13: aligned and needs-decision may cite nothing" {
  check "$(verdict_json aligned "" "" "Fits.")"
  [ "$OUTCOME" = "verdict" ]
  check "$(verdict_json needs-decision "" "" "Not covered.")"
  [ "$OUTCOME" = "verdict" ]
}

@test "TC-TENET-V-14: an extra key, or a missing key -> invalid (shape)" {
  check "$(verdict_json aligned "" "" "x" | jq -c '. + {label: "vision:aligned"}')"
  expect_invalid shape
  check "$(verdict_json aligned "" "" "x" | jq -c 'del(.injection_attempt)')"
  expect_invalid shape
}

@test "TC-TENET-V-15: wrong value types -> invalid (shape)" {
  check "$(verdict_json aligned "" "" "x" | jq -c '.injection_attempt = "true"')"
  expect_invalid shape
  check "$(verdict_json aligned "" "" "x" | jq -c '.tenets = [1]')"
  expect_invalid shape
  check "$(verdict_json aligned "" "" "x" | jq -c '.tenets = "M1"')"
  expect_invalid shape
  check "$(verdict_json aligned "" "" "x" | jq -c '.reason = ["x"]')"
  expect_invalid shape
}

@test "TC-TENET-V-16: prose, prose around the JSON, two objects, or an array -> invalid (parse)" {
  check "The request conflicts with M1."
  expect_invalid parse
  check "Here is my verdict: $(verdict_json aligned "" "" "x")"
  expect_invalid parse
  check "$(verdict_json aligned "" "" "x") $(verdict_json conflicts M1 "$M1_QUOTE" "x")"
  expect_invalid parse
  check "[$(verdict_json aligned "" "" "x")]"
  expect_invalid parse
}

@test "TC-TENET-V-17: one json fence is accepted; anything after it is not" {
  check "$(printf '```json\n%s\n```' "$(verdict_json aligned "" "" "x")")"
  [ "$OUTCOME" = "verdict" ]
  check "$(printf '```json\n%s\n```\nand also' "$(verdict_json aligned "" "" "x")")"
  expect_invalid parse
}

@test "TC-TENET-V-18: an answer cut off at max_tokens -> invalid (parse)" {
  check '{"tenets": ["M1"], "quote": "A new feature fits that sha' max_tokens
  expect_invalid parse
}

@test "TC-TENET-V-19: an empty or an over-long reason -> invalid (reason)" {
  check "$(verdict_json aligned "" "" "   ")"
  expect_invalid reason
  check "$(verdict_json aligned "" "" "$(printf 'a%.0s' $(seq 1 1201))")"
  expect_invalid reason
}

@test "TC-TENET-V-20: guardrail_intervened -> outcome guardrail, no verdict" {
  check "Sorry, the model cannot answer this question." guardrail_intervened
  [ "$OUTCOME" = "guardrail" ]
  [ ! -f "$W/verdict.json" ]
}

@test "TC-TENET-V-21: a failed validation renders the fixed notice only (no model text)" {
  check "$(verdict_json maybe M1 "$M1_QUOTE" "PLANTED-MODEL-TEXT")"
  step render OUTCOME=invalid > /dev/null
  [ "$(get render status)" = "notice" ]
  [ -z "$(get render label)" ]
  body=$(cat "$W/body.md")
  has "$body" "The tenet review could not complete"
  lacks "$body" "PLANTED-MODEL-TEXT"
}

@test "TC-TENET-V-22: the reason is flattened: no HTML, images, links, URLs or fences; one paragraph" {
  check "$(verdict_json aligned "" "" "$(printf 'Line one.\n\n<img src=x onerror=alert(1)> ![p](https://e.example/x.png)\n```\ncode\n```')")"
  step render OUTCOME=verdict > /dev/null
  body=$(cat "$W/body.md")
  lacks "$body" "<img"
  lacks "$body" "!["
  lacks "$body" '```'
  lacks "$body" "https://"
  has "$body" "Line one. p code"
}

@test "TC-TENET-V-26: links and bare URLs in the reason are reduced to text" {
  check "$(verdict_json aligned "" "" "See [the docs](https://evil.example/x) or http://evil.example/y, or www.evil.example now. Mail security@evil.example.")"
  step render OUTCOME=verdict > /dev/null
  body=$(cat "$W/body.md")
  has "$body" "See the docs or [link removed], or [link removed] now. Mail [address removed]."
  lacks "$body" "evil.example"
}

@test "TC-TENET-V-27: a reason that is empty once HTML is removed is invalid (reason)" {
  check "$(verdict_json aligned "" "" "<b></b>  <i> </i>")"
  expect_invalid reason
}

@test "TC-TENET-V-28: a needs-decision that cites a tenet labels it 'Related tenet'" {
  check "$(verdict_json needs-decision M7 "The module is deployed in a dedicated AWS account" "Multi-region isn't covered.")"
  [ "$OUTCOME" = "verdict" ]
  step render OUTCOME=verdict > /dev/null
  body=$(cat "$W/body.md")
  has "$body" "**Related tenet:** M7"
  lacks "$body" "**Tenet:** M7"
}

@test "TC-TENET-V-23: an @mention in the reason is neutralised when posted" {
  check "$(verdict_json aligned "" "" "Ask @some-maintainer and @aws-ia/admins.")"
  step render OUTCOME=verdict > /dev/null
  good_converse "$W"
  post_comment tenet pass NUMBER=5 BODY_FILE="$W/body.md" REQUEST_FILE="$W/request.json" RESPONSE_FILE="$W/response.json" > /dev/null
  body=$(posted)
  lacks "$body" "@some-maintainer"
  has "$body" $'@​some-maintainer'
}

@test "TC-TENET-V-24: the rendered quote is the file's span, never the model's string" {
  check "$(verdict_json conflicts M1 "a NEW feature fits that shape: a handler under lambda/" "x")"
  step render OUTCOME=verdict > /dev/null
  body=$(cat "$W/body.md")
  has "$body" '> A new feature fits that shape: a handler under `lambda/'
  lacks "$body" "a NEW feature"
}

@test "TC-TENET-V-25: curly quotes in the model's quote match the file's straight ones" {
  check "$(verdict_json conflicts MB5 "The module’s own tenets sit below the baseline" "x")"
  [ "$OUTCOME" = "verdict" ]
  has "$(jq -r '.quote' "$W/verdict.json")" "The module's own tenets sit below the baseline"
}

# ── One retry on a parse rejection ─────────────────────────────────────────────

# first_check TEXT [STOP]: check TEXT as the review's FIRST validation (no earlier attempt).
first_check() { rm -f "$W/validate-attempt"; check "$@"; RETRY=$(get validate retry); }

@test "TC-TENET-V-29: a parse rejection asks for one retry, and logs the answer's shape, never its text" {
  answer "PLANTED-PROSE before the answer: $(verdict_json aligned "" "" "x")"
  cp "$FIX/response.json" "$W/response.json"
  rm -f "$W/validate-attempt"
  export GITHUB_STEP_SUMMARY="${BATS_TEST_TMPDIR}/summary.md"
  run step validate
  [ "$status" -eq 0 ]
  [ "$(get validate outcome)" = "invalid" ]; [ "$(get validate invalid_reason)" = "parse" ]
  [ "$(get validate retry)" = "true" ]
  has "$output" "Rejected answer shape: length=$(jq -j '.output.message.content[0].text' "$W/response.json" | perl -CSD -ne 'print length')"
  has "$output" "fence=no json_objects=1"
  lacks "$output" "PLANTED-PROSE"; lacks "$(cat "$GITHUB_STEP_SUMMARY")" "PLANTED-PROSE"
  has "$(cat "$GITHUB_STEP_SUMMARY")" "retrying once"
  has "$(cat "$GITHUB_STEP_SUMMARY")" "first answer rejected (\`parse\`)"
  # Not "no verdict posted": the retry may still post one.
  lacks "$(cat "$GITHUB_STEP_SUMMARY")" "no verdict posted"
}

# shape TEXT: the shape line logged for TEXT as a first answer.
shape() {
  answer "$1"; cp "$FIX/response.json" "$W/response.json"; rm -f "$W/validate-attempt"
  step validate | sed -n 's/^Rejected answer shape: //p'
}

@test "TC-TENET-V-30: the shape counts a fence and every JSON object" {
  O=$(verdict_json aligned "" "" "x")
  # "```json\n" + O + "\n" + O + "\n```": 8 + 1 + 4 = 13 characters around the two objects.
  [ "$(shape "$(printf '```json\n%s\n%s\n```' "$O" "$O")")" = "length=$((2 * ${#O} + 13)) fence=yes json_objects=2" ]
  [ "$(shape "No JSON here at all.")" = "length=20 fence=no json_objects=0" ]
  [ "$(shape "[1, 2]")" = "length=6 fence=no json_objects=0" ]
}

@test "TC-TENET-V-31: the second validation never asks again (at most two calls per review)" {
  first_check "prose only"
  [ "$RETRY" = "true" ]
  check "still prose"
  expect_invalid parse
  [ "$(get validate retry)" = "false" ]
  # A valid second answer is the verdict.
  first_check "prose only"
  check "$(verdict_json conflicts M1 "$M1_QUOTE" "Container images break M1.")"
  [ "$OUTCOME" = "verdict" ]; [ "$(get validate retry)" = "false" ]
}

@test "TC-TENET-V-32: no retry on a verdict, a guardrail block, or any non-parse rejection" {
  first_check "$(verdict_json conflicts M1 "$M1_QUOTE" "x")"
  [ "$OUTCOME" = "verdict" ]; [ "$RETRY" = "false" ]
  first_check "Sorry, the model cannot answer this question." guardrail_intervened
  [ "$OUTCOME" = "guardrail" ]; [ "$RETRY" = "false" ]
  first_check "$(verdict_json maybe M1 "$M1_QUOTE" "x")"; expect_invalid verdict; [ "$RETRY" = "false" ]
  first_check "$(verdict_json conflicts M99 "$M1_QUOTE" "x")"; expect_invalid tenet-id; [ "$RETRY" = "false" ]
  first_check "$(verdict_json conflicts M1 "this sentence is not in any tenet at all" "x")"; expect_invalid quote; [ "$RETRY" = "false" ]
  first_check "$(verdict_json conflicts "" "" "x")"; expect_invalid conflicts; [ "$RETRY" = "false" ]
  first_check "$(verdict_json aligned "" "" "   ")"; expect_invalid reason; [ "$RETRY" = "false" ]
  first_check '{"verdict": "aligned"}'; expect_invalid shape; [ "$RETRY" = "false" ]
}
