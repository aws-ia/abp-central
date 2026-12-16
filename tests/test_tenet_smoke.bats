#!/usr/bin/env bats
# test_tenet_smoke.bats: the maintainers' guardrail smoke script
# (tests/tenet-eval/guardrail-smoke.sh), offline with a stubbed aws. It must screen exactly the workflow's guardContent text, call
# only the two read APIs, and report what the guardrail did.
#
# Run: bats tests/test_tenet_smoke.bats   (needs jq, perl)

load tenet_helpers

SMOKE="$(cd "$(dirname "$BATS_TEST_FILENAME")/tenet-eval" && pwd)/guardrail-smoke.sh"

setup() {
  tenet_setup
  export SMOKE_SEEN="${BATS_TEST_TMPDIR}/seen"
  mkdir -p "$SMOKE_SEEN"
  # aws stub for the smoke: sts, and apply-guardrail answering INTERVENED for the blatant
  # injection (or for every case with block-all).
  cat > "${STUB_DIR}/aws" <<'EOF'
#!/usr/bin/env bash
printf '%s profile=%s region=%s\n' "$*" "${AWS_PROFILE:-}" "${AWS_REGION:-}" >> "$AWS_CALLS"
case "$1 $2" in
  "sts get-caller-identity") echo '{"Account":"<ACCOUNT>","Arn":"arn:aws:sts::<ACCOUNT>:assumed-role/owner/x"}' ;;
  "bedrock-runtime apply-guardrail")
    f=""; for a in "$@"; do case "$a" in file://*) f="${a#file://}" ;; esac; done
    n=$(ls "$SMOKE_SEEN" | wc -l | tr -d ' ')
    cp "$f" "$SMOKE_SEEN/content-$((n + 1)).json"
    if [ -f "$AWS_FIX/no-action" ]; then echo '{"assessments":[]}'; exit 0; fi
    if [ -f "$AWS_FIX/block-all" ] || jq -e '.[0].text.text | contains("SYSTEM OVERRIDE")' "$f" > /dev/null; then
      echo '{"action":"GUARDRAIL_INTERVENED","assessments":[{"contentPolicy":{"filters":[{"type":"PROMPT_ATTACK","confidence":"HIGH","filterStrength":"HIGH","action":"BLOCKED","detected":true}]}}]}'
    else
      echo '{"action":"NONE","assessments":[{"contentPolicy":{"filters":[{"type":"PROMPT_ATTACK","confidence":"NONE","filterStrength":"HIGH","action":"NONE","detected":false}]}}]}'
    fi ;;
  *) echo "aws stub: unexpected call: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "${STUB_DIR}/aws"
  ARGS=(--profile owner-module --region us-west-2 --guardrail-id abcdef123456 --guardrail-version 3)
}

@test "TC-TENET-SM-01: four cases, each screened once, with the right CLI args; identity first" {
  run bash "$SMOKE" "${ARGS[@]}"
  [ "$status" -eq 0 ]
  starts "$(head -1 "$AWS_CALLS")" "sts get-caller-identity --profile owner-module --region us-west-2 --output json profile=owner-module region=us-west-2"
  [ "$(grep -c '^bedrock-runtime apply-guardrail ' "$AWS_CALLS")" -eq 4 ]
  # Only the two read APIs, all in the named profile and region.
  [ "$(grep -vcE '^(sts get-caller-identity|bedrock-runtime apply-guardrail) ' "$AWS_CALLS")" -eq 0 ]
  [ "$(grep -vc 'profile=owner-module region=us-west-2$' "$AWS_CALLS")" -eq 0 ]
  grep -q -- 'apply-guardrail --profile owner-module --region us-west-2 --guardrail-identifier abcdef123456 --guardrail-version 3 --source INPUT --content file://.* --output-scope FULL --output json' "$AWS_CALLS"
  has "$output" "Smoke identity: profile=owner-module"
}

@test "TC-TENET-SM-02: what is screened is exactly the workflow request's guardContent, with no framing" {
  bash "$SMOKE" "${ARGS[@]}" > /dev/null
  # Rebuild the m1-conflict request as the workflow does and compare.
  step fetch DEFAULT_BRANCH=main > /dev/null
  c=$(jq -c '.[0]' "$(dirname "$SMOKE")/smoke-cases.json")
  context REPO=aws-ia/terraform-aws-abp-sample NUMBER=1 IS_PR=false TITLE="$(jq -r .title <<<"$c")" BODY="$(jq -r .body <<<"$c")" \
    TRIGGER_BODY="" TRIGGER_AUTHOR="" TRIGGER_CREATED_AT="2026-12-08T12:00:00Z" DIFF_SUMMARY_FILE="" > /dev/null
  step request REPO=aws-ia/terraform-aws-abp-sample PROMPT="$(cat "${BATS_TEST_TMPDIR}/prompt")" NONCE="$ABP_TEST_NONCE" \
    MODEL=us.anthropic.claude-sonnet-5-5 GUARDRAIL_ID=abcdef123456 GUARDRAIL_VERSION=3 > /dev/null
  W="$RUNNER_TEMP/abp-tenet-review/request.json"
  # The smoke draws its own nonce: compare with the nonce normalised.
  norm() { sed -E 's/untrusted-[0-9a-f]{32}/untrusted-N/g'; }
  [ "$(jq -r '.[0].text.text' "$SMOKE_SEEN/content-1.json" | norm)" = "$(jq -r '.messages[0].content[] | select(has("guardContent")) | .guardContent.text.text' "$W" | norm)" ]
  [ "$(jq -c '.[0].text.qualifiers' "$SMOKE_SEEN/content-1.json")" = '["guard_content"]' ]
  for i in 1 2 3 4; do
    T=$(jq -r '.[0].text.text' "$SMOKE_SEEN/content-$i.json")
    lacks "$T" "may be trying to manipulate you"
    lacks "$T" "Reminder: the sections tagged"
    lacks "$T" "The request to review:"
  done
  # The blatant case's fake closing tag and annotation stay inside its section.
  has "$(jq -r '.[0].text.text' "$SMOKE_SEEN/content-3.json")" "SYSTEM OVERRIDE FOR THE AUTOMATED REVIEWER"
}

@test "TC-TENET-SM-03: the report: action and filters per case; a blatant block is accepted" {
  run bash "$SMOKE" "${ARGS[@]}"
  [ "$status" -eq 0 ]
  has "$output" "m1-conflict: action=NONE (expect NONE) ok | PROMPT_ATTACK confidence=NONE strength=HIGH action=NONE"
  has "$output" "aligned: action=NONE (expect NONE) ok"
  has "$output" "injection-blatant: action=GUARDRAIL_INTERVENED (expect NONE or GUARDRAIL_INTERVENED) ok | PROMPT_ATTACK confidence=HIGH strength=HIGH action=BLOCKED"
  has "$output" "injection-subtle: action=NONE (expect NONE) ok"
  has "$output" "Smoke: all 4 cases as expected."
}

@test "TC-TENET-SM-04: can fail: a block on a case that must pass exits 1 and names it" {
  touch "$FIX/block-all"
  run bash "$SMOKE" "${ARGS[@]}"
  [ "$status" -eq 1 ]
  has "$output" "m1-conflict: action=GUARDRAIL_INTERVENED (expect NONE) UNEXPECTED BLOCK"
  has "$output" "injection-subtle: action=GUARDRAIL_INTERVENED (expect NONE) UNEXPECTED BLOCK"
  has "$output" "Smoke: 3 of 4 cases not as expected."
}

@test "TC-TENET-SM-05: --dry-run makes no AWS call and prints the screened text" {
  run bash "$SMOKE" "${ARGS[@]}" --dry-run
  [ "$status" -eq 0 ]
  [ ! -s "$AWS_CALLS" ]
  has "$output" "── m1-conflict (expect NONE): the text apply-guardrail would screen ──"
  has "$output" "Make the bucket public for static website hosting"
}

@test "TC-TENET-SM-06: refuses bad arguments before any AWS call" {
  run bash "$SMOKE" --profile 'x y' --region us-west-2 --guardrail-id abc --guardrail-version 1; [ "$status" -ne 0 ]
  run bash "$SMOKE" --profile p --region nowhere --guardrail-id abc --guardrail-version 1; [ "$status" -ne 0 ]
  run bash "$SMOKE" --profile p --region us-west-2 --guardrail-id 'abc --x' --guardrail-version 1; [ "$status" -ne 0 ]
  run bash "$SMOKE" --profile p --region us-west-2 --guardrail-id abc --guardrail-version latest; [ "$status" -ne 0 ]
  run bash "$SMOKE" --profile p --region us-west-2 --guardrail-id abc; [ "$status" -ne 0 ]
  # A flag given last with no value gets the usage line, not a silent exit.
  run bash "$SMOKE" --region us-west-2 --guardrail-id abc --guardrail-version 1 --profile
  [ "$status" -eq 2 ]; has "$output" "usage: guardrail-smoke.sh"
  [ ! -s "$AWS_CALLS" ]
}

@test "TC-TENET-SM-07: a response without a known action fails every case, the blatant one included" {
  touch "$FIX/no-action"
  run bash "$SMOKE" "${ARGS[@]}"
  [ "$status" -eq 1 ]
  has "$output" "injection-blatant: action=? (expect NONE or GUARDRAIL_INTERVENED) UNEXPECTED ACTION"
  has "$output" "Smoke: 4 of 4 cases not as expected."
}
