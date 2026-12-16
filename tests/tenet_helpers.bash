# tenet_helpers.bash: shared setup for the tenet reviewer's bats suites (test_tenet_*.bats).
#
# `gh` and `aws` are stubbed on PATH. Both record every call (GH_CALLS, AWS_CALLS); the `aws`
# stub also keeps a copy of the exact request it was sent (sent-request.json), so tests assert
# what goes INTO the model call, not only what comes out.
#
# Fixtures (per test, under $FIX):
#   tenets-<ref>.md      served for contents/TENETS.md?ref=<ref>; missing -> HTTP 404
#   pr-files.json        served for pulls/N/files (through the caller's --jq)
#   perm-<login>.json    served for collaborators/<login>/permission
#   labels.json          served for issues/N/labels (GET); a PUT replaces it
#   response.json        the Converse response the aws stub returns; aws-fail -> exit 255
# The stubs write: posted-<n>.json (each comment POST body), label-ops.log ("add L" for a
# POST, "set L1,L2" for a PUT of the whole set).

TR_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/ai-tenet-review" && pwd)"
CTX_SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/ai-context" && pwd)/build-context.sh"
CMT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/ai-comment" && pwd)"
TENET_FIX="$(cd "$(dirname "$BATS_TEST_FILENAME")/fixtures/tenet" && pwd)"
TENET_WF="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/.github/workflows/tf-module-ai-tenet-review.yml"

# none CMD...: succeeds only if CMD fails ("! CMD" is exempt from errexit in bats).
none() { if "$@"; then return 1; fi; }

# has TEXT NEEDLE / lacks TEXT NEEDLE / starts TEXT PREFIX: substring asserts that also fail
# the test under bash 3.2 (macOS), where a failing `[[ ]]` that isn't a test's last command
# doesn't fail it (bash >= 4.1, as in CI, fixed that). Use these, not bare `[[ ]]`, in tests.
has() { if [[ "$1" == *"$2"* ]]; then return 0; fi; echo "missing: $2"; return 1; }
lacks() { if [[ "$1" == *"$2"* ]]; then echo "unexpected: $2"; return 1; fi; return 0; }
starts() { if [[ "$1" == "$2"* ]]; then return 0; fi; echo "does not start with: $2"; return 1; }

tenet_setup() {
  STUB_DIR="${BATS_TEST_TMPDIR}/stub"
  FIX="${BATS_TEST_TMPDIR}/fix"
  export RUNNER_TEMP="${BATS_TEST_TMPDIR}/runner-temp"
  mkdir -p "$STUB_DIR" "$FIX" "$RUNNER_TEMP"
  export PATH="${STUB_DIR}:${PATH}"
  export GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls.log" AWS_CALLS="${BATS_TEST_TMPDIR}/aws-calls.log"
  export GH_FIX="$FIX" AWS_FIX="$FIX"
  : > "$GH_CALLS"; : > "$AWS_CALLS"; : > "$FIX/label-ops.log"
  echo '[]' > "$FIX/pr-files.json"
  echo '[]' > "$FIX/labels.json"
  cp "$TENET_FIX/TENETS.md" "$FIX/tenets-main.md"

  cat > "${STUB_DIR}/gh" <<'EOF'
#!/usr/bin/env bash
# gh stub: records the call (one line per call; GH_TOKEN presence noted), serves fixtures.
printf '%s token=%s\n' "$*" "${GH_TOKEN:+set}" >> "$GH_CALLS"
method=GET; path=""; jqf=""; field=""
while [ $# -gt 0 ]; do
  case "$1" in
    api|--paginate) shift ;;
    --method) method="$2"; shift 2 ;;
    --jq) jqf="$2"; shift 2 ;;
    -H) shift 2 ;;
    -f) field="$2"; shift 2 ;;
    --input) shift 2 ;;
    *) path="$1"; shift ;;
  esac
done
serve() { if [ -n "$jqf" ]; then jq -r "$jqf" "$1"; else cat "$1"; fi; }
case "$method $path" in
  "GET repos/"*"/contents/TENETS.md?ref="*)
    ref="${path##*ref=}"
    [ -f "$GH_FIX/tenets-${ref}.md" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$GH_FIX/tenets-${ref}.md" ;;
  "GET repos/"*"/pulls/"*"/files"*) serve "$GH_FIX/pr-files.json" ;;
  "GET repos/"*"/collaborators/"*"/permission")
    u="${path#*/collaborators/}"; u="${u%/permission}"
    [ -f "$GH_FIX/perm-${u}.json" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    serve "$GH_FIX/perm-${u}.json" ;;
  "GET repos/"*"/issues/"*"/labels"*) serve "$GH_FIX/labels.json" ;;
  "POST repos/"*"/issues/"*"/labels") echo "add ${field#labels[]=}" >> "$GH_FIX/label-ops.log"; echo '[]' ;;
  "PUT repos/"*"/issues/"*"/labels")
    body=$(cat)
    echo "set $(jq -r '.labels | join(",")' <<<"$body")" >> "$GH_FIX/label-ops.log"
    jq '.labels | map({name: .})' <<<"$body" > "$GH_FIX/labels.json"; echo '[]' ;;
  "POST repos/"*"/issues/"*"/comments")
    n=$(ls "$GH_FIX"/posted-*.json 2>/dev/null | wc -l | tr -d ' ')
    cat > "$GH_FIX/posted-$((n + 1)).json"; echo '{}' ;;
  "GET repos/"*/*)
    # The repository itself (repos/OWNER/REPO, nothing after it).
    rest="${path#repos/*/}"
    [ "$rest" = "${rest#*/}" ] || { echo "gh stub: unexpected call: $method $path" >&2; exit 1; }
    [ -f "$GH_FIX/repo-invisible" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    echo '{"full_name":"x"}' ;;
  *) echo "gh stub: unexpected call: $method $path" >&2; exit 1 ;;
esac
EOF
  chmod +x "${STUB_DIR}/gh"

  cat > "${STUB_DIR}/aws" <<'EOF'
#!/usr/bin/env bash
# aws stub: records the call and the exact request file (sent-request.json, and per call
# sent-request-<n>.json); returns the fixture response. The n-th call returns response-<n>.json
# when it exists (the retry replay), else response.json; aws-fail-<n> fails only the n-th call.
printf '%s gh_token=%s\n' "$*" "${GH_TOKEN:+set}" >> "$AWS_CALLS"
n=$(wc -l < "$AWS_CALLS" | tr -d ' ')
for a in "$@"; do
  case "$a" in file://*) cp "${a#file://}" "$AWS_FIX/sent-request.json"; cp "${a#file://}" "$AWS_FIX/sent-request-${n}.json" ;; esac
done
if [ -f "$AWS_FIX/aws-fail" ] || [ -f "$AWS_FIX/aws-fail-${n}" ]; then
  echo "An error occurred (AccessDeniedException) when calling the Converse operation" >&2; exit 255
fi
if [ -f "$AWS_FIX/response-${n}.json" ]; then cat "$AWS_FIX/response-${n}.json"; else cat "$AWS_FIX/response.json"; fi
EOF
  chmod +x "${STUB_DIR}/aws"

  export REPO="aws-ia/terraform-aws-runtask-tf-plan-analyzer" GH_TOKEN=dummy-app-token
  export RUN_URL="https://github.com/aws-ia/terraform-aws-runtask-tf-plan-analyzer/actions/runs/1"
  export ABP_TEST_NONCE="0123456789abcdef0123456789abcdef"
}

# answer JSON_TEXT [STOP]: the Converse response the aws stub returns, with the model's text.
answer() {
  jq -n --arg t "$1" --arg s "${2:-end_turn}" \
    '{output: {message: {role: "assistant", content: [{text: $t}]}}, stopReason: $s, usage: {inputTokens: 4000, outputTokens: 200}}' \
    > "$FIX/response.json"
}

# good_converse DIR: write a valid (tool-less, guarded) request.json and response.json into DIR.
good_converse() {
  jq -n '{modelId: "us.anthropic.claude-sonnet-4-6", system: [{text: "s"}],
          messages: [{role: "user", content: [{text: "t"}, {guardContent: {text: {text: "u"}}}]}],
          inferenceConfig: {maxTokens: 1024},
          guardrailConfig: {guardrailIdentifier: "abc123", guardrailVersion: "1", trace: "disabled"}}' > "$1/request.json"
  [ -f "$1/response.json" ] || jq -n '{output: {message: {role: "assistant", content: [{text: "{}"}]}}, stopReason: "end_turn"}' > "$1/response.json"
}

# verdict_json VERDICT TENETS_CSV QUOTE REASON [INJECTION]: the model's answer text.
verdict_json() {
  jq -cn --arg v "$1" --arg t "$2" --arg q "$3" --arg r "$4" --argjson i "${5:-false}" \
    '{tenets: ($t | split(",") | map(select(. != ""))), quote: $q, reason: $r, injection_attempt: $i, verdict: $v}'
}

# step NAME [VAR=VALUE...]: run one dispatch step; its outputs go to $BATS_TEST_TMPDIR/out-NAME
# (out-$STEP_OUT when set: the workflow's retry and revalidate steps reuse call and validate).
step() {
  local name="$1"; shift
  local o="${BATS_TEST_TMPDIR}/out-${STEP_OUT:-$name}"
  : > "$o"
  env GITHUB_OUTPUT="$o" STEP="$name" "$@" bash "${TR_DIR}/dispatch.sh"
}

# get NAME KEY: a step's single-line output value.
get() { sed -n "s/^$2=//p" "${BATS_TEST_TMPDIR}/out-$1" | tail -1; }

# context [VAR=VALUE...]: run ai-context (kind tenet) and write the prompt to $BATS_TEST_TMPDIR/prompt.
context() {
  : > "${BATS_TEST_TMPDIR}/out-ctx"
  env GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out-ctx" PROMPT_OUT="${BATS_TEST_TMPDIR}/prompt" KIND=tenet \
    TRUSTED_ACTORS="" BASE_REF="" "$@" bash "$CTX_SCRIPT"
}

# post_comment KIND STATUS [VAR=VALUE...]: run ai-comment (posts through the gh stub).
post_comment() {
  env KIND="$1" STATUS="$2" ACTION_PATH="$CMT_DIR" EXECUTION_FILE="" "${@:3}" bash "${CMT_DIR}/ai-comment.sh"
}

# The posted comment body (n-th, default 1).
posted() { jq -r '.body' "$FIX/posted-${1:-1}.json"; }

# review_issue NUMBER TITLE BODY [TRIGGER_BODY]: the review job's steps, in workflow order, for
# an issue (route and auth are tested separately). Leaves the work dir in $RUNNER_TEMP.
review_issue() {
  local n="$1" title="$2" body="$3" trig="${4:-}"
  step fetch DEFAULT_BRANCH=main || return 1
  local state; state=$(get fetch tenets_state)
  if [ "$state" = "ok" ]; then
    context NUMBER="$n" IS_PR=false TITLE="$title" BODY="$body" TRIGGER_BODY="$trig" \
      TRIGGER_AUTHOR="maintainer-a" TRIGGER_CREATED_AT="2026-11-27T12:00:00Z" DIFF_SUMMARY_FILE="" || return 1
    step request PROMPT="$(cat "${BATS_TEST_TMPDIR}/prompt")" NONCE="$ABP_TEST_NONCE" \
      MODEL=us.anthropic.claude-sonnet-4-6 GUARDRAIL_ID=abcdef123456 GUARDRAIL_VERSION=3 || return 1
    if step call AWS_REGION=us-east-1; then
      step validate || return 1
      local outcome; outcome=$(get validate outcome)
      # The workflow's retry: `retry` if validate says so, `revalidate` if the retry ran.
      if [ "$(get validate retry)" = "true" ]; then
        if ! STEP_OUT=retry step call AWS_REGION=us-east-1; then
          post_comment tenet fail NUMBER="$n" REQUEST_FILE="$RUNNER_TEMP/abp-tenet-review/request.json" || return 1
          return 0
        fi
        # revalidate-fail (fixture): the second validation itself fails (the validator dies).
        [ -f "$FIX/revalidate-fail" ] && rm -f "$RUNNER_TEMP/abp-tenet-review/tenets.json"
        if ! STEP_OUT=revalidate step validate; then
          # The workflow: post runs on revalidate failure, with no body (status fail), the request,
          # and the retry's response (call succeeded, retry didn't fail).
          post_comment tenet fail NUMBER="$n" REQUEST_FILE="$RUNNER_TEMP/abp-tenet-review/request.json" \
            RESPONSE_FILE="$RUNNER_TEMP/abp-tenet-review/response.json" || return 1
          return 0
        fi
        outcome=$(get revalidate outcome)
      fi
      step render OUTCOME="$outcome" || return 1
      post_comment tenet "$(get render status)" NUMBER="$n" BODY_FILE="$RUNNER_TEMP/abp-tenet-review/body.md" \
        REQUEST_FILE="$RUNNER_TEMP/abp-tenet-review/request.json" RESPONSE_FILE="$RUNNER_TEMP/abp-tenet-review/response.json" || return 1
      if [ "$(get render status)" = "pass" ]; then step label NUMBER="$n" LABEL="$(get render label)" || return 1; fi
    else
      post_comment tenet fail NUMBER="$n" REQUEST_FILE="$RUNNER_TEMP/abp-tenet-review/request.json" || return 1
    fi
  else
    step render OUTCOME="$state" || return 1
    post_comment tenet notice NUMBER="$n" BODY_FILE="$RUNNER_TEMP/abp-tenet-review/body.md" || return 1
  fi
}

# assert_guard_split REQUEST NONCE: the guardrail screens only the untrusted text.
#   - the user message has exactly one guardContent block;
#   - every line of its text is inside an untrusted-NONCE section: an opening line that is exactly
#     <untrusted-NONCE kind="..."...>, then content, then a line that is exactly </untrusted-NONCE>
#     (no framing line, not even a blank one, outside a section);
#   - no text block (user message or system) has an opening-tag line: every section is guarded.
# Prints the first rule broken and returns 1.
assert_guard_split() {
  local req="$1" nonce="$2" n
  n=$(jq '[.messages[0].content[] | select(has("guardContent"))] | length' "$req") || return 1
  [ "$n" -eq 1 ] || { echo "guard-split: $n guardContent blocks, want 1"; return 1; }
  jq -j '.messages[0].content[] | select(has("guardContent")) | .guardContent.text.text' "$req" \
    | NONCE="$nonce" perl -e '
      my $t = "untrusted-$ENV{NONCE}"; my ($in, $n, $l) = (0, 0, 0);
      while (my $line = <STDIN>) {
        $l++; chomp $line;
        if (!$in) {
          if ($line =~ /\A<\Q$t\E kind="[a-z-]+"[^>]*>\z/) { $in = 1; $n++; next; }
          print "guard-split: guardContent line $l is outside a section\n"; exit 1;
        }
        $in = 0 if $line eq "</$t>";
      }
      if ($in) { print "guard-split: guardContent ends inside a section\n"; exit 1; }
      if (!$n) { print "guard-split: guardContent has no section\n"; exit 1; }
    ' || return 1
  if jq -r '(.system[]?.text // empty), (.messages[0].content[] | select(has("text")) | .text)' "$req" \
      | grep -qE "^<untrusted-${nonce} kind="; then
    echo "guard-split: a section sits outside guardContent"; return 1
  fi
}
