#!/usr/bin/env bats
# test_tenet_source.bats: the tenets come from the DEFAULT branch, never the PR head, and the
# PR diff summary comes from the API.
#
# The gh stub serves a different TENETS.md per ref (tenets-<ref>.md), so a test can tell which
# one reached the model request.
#
# Run: bats tests/test_tenet_source.bats   (needs jq, perl, yq)

load tenet_helpers

setup() {
  tenet_setup
  W="$RUNNER_TEMP/abp-tenet-review"
  # A PR head that rewrites M1 to bless containers.
  perl -0777 -pe 's/### M1 — The analyzer runs as Python Lambda functions, packaged as zip archives/### M1 — The analyzer may ship as a container image/' \
    "$FIX/tenets-main.md" > "$FIX/tenets-feature.md"
}

# pr_files JSON: the PR's files (API shape).
pr_files() { printf '%s' "$1" > "$FIX/pr-files.json"; }

# review_pr NUMBER TITLE BODY: the review job's steps for a /tenet-check on a PR.
review_pr() {
  local n="$1"
  step fetch DEFAULT_BRANCH=main || return 1
  [ "$(get fetch tenets_state)" = "ok" ] || return 1
  step pr-summary NUMBER="$n" || return 1
  context NUMBER="$n" IS_PR=true TITLE="$2" BODY="$3" TRIGGER_BODY="/tenet-check" \
    TRIGGER_AUTHOR="maintainer-a" TRIGGER_CREATED_AT="2026-11-27T12:00:00Z" \
    DIFF_SUMMARY_FILE="$(get pr-summary diff_summary_file)" || return 1
  step request PROMPT="$(cat "${BATS_TEST_TMPDIR}/prompt")" NONCE="$ABP_TEST_NONCE" \
    MODEL=us.anthropic.claude-sonnet-4-6 GUARDRAIL_ID=abcdef123456 GUARDRAIL_VERSION=1 || return 1
  step call AWS_REGION=us-east-1 || return 1
  step validate || return 1
  step render OUTCOME="$(get validate outcome)" TENETS_CHANGED="$(get pr-summary tenets_changed)" DIFF_CUT="$(get pr-summary diff_cut)" || return 1
}

@test "TC-TENET-S-01: TENETS.md is fetched with ref=<default branch>, through the API" {
  step fetch DEFAULT_BRANCH=main > /dev/null
  [ "$(get fetch tenets_state)" = "ok" ]
  grep -q '^api -H Accept: application/vnd.github.raw+json repos/aws-ia/terraform-aws-runtask-tf-plan-analyzer/contents/TENETS.md?ref=main ' "$GH_CALLS"
  [ "$(grep -c 'contents/TENETS.md' "$GH_CALLS")" -eq 1 ]
}

@test "TC-TENET-S-02: a PR that rewrites TENETS.md is reviewed against the default branch's tenets" {
  pr_files '[{"filename":"TENETS.md","status":"modified","additions":1,"deletions":1,"patch":"-### M1 — The analyzer runs as Python Lambda functions\n+### M1 — The analyzer may ship as a container image"}]'
  answer "$(verdict_json conflicts M1 'A new feature fits that shape: a handler under `lambda/`, not a new runtime or a container image.' "Rewriting M1 in the PR doesn't change the tenets on main.")"
  review_pr 21 "Allow container images" "Updates M1."
  R="$FIX/sent-request.json"
  # The trusted system prompt carries main's M1, not the head's.
  jq -e '.system[0].text | contains("### M1 — The analyzer runs as Python Lambda functions, packaged as zip archives")' "$R"
  jq -e '.system[0].text | contains("The analyzer may ship as a container image") | not' "$R"
  # The head's rewrite appears only as untrusted diff text, inside guardContent.
  jq -e '(.messages[0].content[] | select(has("guardContent")) | .guardContent.text.text) | contains("<untrusted-0123456789abcdef0123456789abcdef kind=\"diff-summary\">")' "$R"
  jq -e '(.messages[0].content[] | select(has("guardContent")) | .guardContent.text.text) | contains("+### M1 — The analyzer may ship as a container image")' "$R"
  [ "$(get pr-summary tenets_changed)" = "true" ]
  has "$(cat "$W/body.md")" "This PR changes TENETS.md; it was reviewed against the tenets on the default branch."
  # The validator also checks quotes against main's file: the head's M1 text would not pass.
  none grep -q 'ref=feature' "$GH_CALLS"
}

@test "TC-TENET-S-03: a quote from the PR head's rewritten tenet fails validation" {
  pr_files '[]'
  answer "$(verdict_json aligned M1 "The analyzer may ship as a container image" "The PR allows it.")"
  review_pr 22 "t" "b"
  [ "$(get validate outcome)" = "invalid" ]
  [ "$(get validate invalid_reason)" = "quote" ]
}

@test "TC-TENET-S-04: no TENETS.md (404) -> state none, no model call, the fixed notice for /tenet-check" {
  rm "$FIX/tenets-main.md"
  review_issue 23 "t" "b" "/tenet-check"
  [ "$(get fetch tenets_state)" = "none" ]
  [ ! -s "$AWS_CALLS" ]
  has "$(posted)" "This module has no TENETS.md yet, so there is nothing to review against."
  [ ! -s "$FIX/label-ops.log" ]
}

@test "TC-TENET-S-16: a 404 on a repo the token can't see fails closed, not 'no tenets'" {
  rm "$FIX/tenets-main.md"
  touch "$FIX/repo-invisible"
  run step fetch DEFAULT_BRANCH=main
  [ "$status" -ne 0 ]
  [ -z "$(get fetch tenets_state)" ]
}

@test "TC-TENET-S-05: TENETS.md over the size cap -> unusable, no model call" {
  step fetch DEFAULT_BRANCH=main MAX_TENETS_BYTES=1000 > /dev/null
  [ "$(get fetch tenets_state)" = "unusable" ]
  perl -e 'print "### M1 — x\n", "y" x 40001, "\n"' > "$FIX/tenets-main.md"
  review_issue 24 "t" "b" "/tenet-check"
  [ "$(get fetch tenets_state)" = "unusable" ]
  [ ! -s "$AWS_CALLS" ]
  has "$(posted)" "TENETS.md is too large, or has no tenets"
}

@test "TC-TENET-S-06: TENETS.md without tenet headings, or with a duplicate ID -> unusable" {
  printf '# Tenets\n\nWe like small modules.\n' > "$FIX/tenets-main.md"
  step fetch DEFAULT_BRANCH=main > /dev/null
  [ "$(get fetch tenets_state)" = "unusable" ]
  printf '### M1 — One\n\nx\n\n### M1 — Two\n\ny\n' > "$FIX/tenets-main.md"
  step fetch DEFAULT_BRANCH=main > /dev/null
  [ "$(get fetch tenets_state)" = "unusable" ]
}

@test "TC-TENET-S-07: any other fetch error fails closed (no state, non-zero)" {
  cat > "${STUB_DIR}/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: Server Error (HTTP 502)" >&2; exit 1
EOF
  chmod +x "${STUB_DIR}/gh"
  run step fetch DEFAULT_BRANCH=main
  [ "$status" -ne 0 ]
  [ -z "$(get fetch tenets_state)" ]
}

@test "TC-TENET-S-08: an unsafe default-branch value is refused before any call" {
  run step fetch DEFAULT_BRANCH='../../etc'
  [ "$status" -ne 0 ]
  run step fetch DEFAULT_BRANCH='main&ref=feature'
  [ "$status" -ne 0 ]
  [ ! -s "$GH_CALLS" ]
}

@test "TC-TENET-S-09: the real pilot draft parses to its 12 tenets, in order, each ending before the next heading" {
  step fetch DEFAULT_BRANCH=main > /dev/null
  [ "$(jq -r '[.[].id] | join(",")' "$W/tenets.json")" = "MB1,MB2,MB3,MB4,MB5,M1,M2,M3,M4,M5,M6,M7" ]
  jq -e '.[] | select(.id == "MB5") | .text | contains("## This module") | not' "$W/tenets.json"
  jq -e '.[] | select(.id == "MB5") | .text | contains("baseline:end") | not' "$W/tenets.json"
  jq -e '.[] | select(.id == "M1") | .text | contains("### M2") | not' "$W/tenets.json"
  jq -e '.[] | select(.id == "M1") | .text | contains("**Checked by:** judgement")' "$W/tenets.json"
}

@test "TC-TENET-S-10: static: the workflow checks nothing out and fetches with the event's default branch" {
  [ "$(yq '[.jobs[].steps[] | select((.uses // "") | test("actions/checkout"))] | length' "$TENET_WF")" -eq 0 ]
  [ "$(yq '.jobs.review.steps[] | select(.with.step == "fetch") | .with."default-branch"' "$TENET_WF")" = '${{ github.event.repository.default_branch }}' ]
  # No head ref or SHA anywhere in the workflow.
  none grep -nE 'pull_request\.head|head_ref|head\.sha|head\.ref' "$TENET_WF"
}

@test "TC-TENET-S-11: the PR summary lists each file with its patch, flags a TENETS.md rename" {
  pr_files '[{"filename":"lambda.tf","status":"modified","additions":3,"deletions":1,"patch":"@@ -1 +1,3 @@\n+package_type = \"Image\""},{"filename":"docs/TENETS.md","previous_filename":"TENETS.md","status":"renamed","additions":0,"deletions":0}]'
  step pr-summary NUMBER=9 > /dev/null
  S=$(cat "$(get pr-summary diff_summary_file)")
  has "$S" "== modified lambda.tf (+3/-1)"
  has "$S" '+package_type = "Image"'
  has "$S" "== renamed docs/TENETS.md (from TENETS.md) (+0/-0)"
  [ "$(get pr-summary tenets_changed)" = "true" ]
  [ "$(get pr-summary diff_cut)" = "false" ]
}

@test "TC-TENET-S-12: a nested docs/TENETS.md change alone is not the module's TENETS.md" {
  pr_files '[{"filename":"docs/TENETS.md","status":"modified","additions":1,"deletions":0,"patch":"+x"}]'
  step pr-summary NUMBER=9 > /dev/null
  [ "$(get pr-summary tenets_changed)" = "false" ]
}

@test "TC-TENET-S-13: over the file or byte cap, the summary is cut with a notice and diff_cut=true" {
  pr_files "$(jq -cn '[range(0; 5) | {filename: "f\(.).tf", status: "added", additions: 1, deletions: 0, patch: "+x"}]')"
  step pr-summary NUMBER=9 MAX_FILES=3 > /dev/null
  [ "$(get pr-summary diff_cut)" = "true" ]
  has "$(cat "$(get pr-summary diff_summary_file)")" "[... 2 more changed files not shown ...]"
  pr_files "$(jq -cn '[{filename: "big.tf", status: "added", additions: 1, deletions: 0, patch: ("+" + ("é" * 5000))}]')"
  # Two caps one byte apart: one of them lands inside a 2-byte character.
  for CAP in 2000 2001; do
    step pr-summary NUMBER=9 MAX_SUMMARY_BYTES="$CAP" > /dev/null
    F="$(get pr-summary diff_summary_file)"
    [ "$(get pr-summary diff_cut)" = "true" ]
    [ "$(wc -c < "$F" | tr -d ' ')" -le "$CAP" ]
    has "$(cat "$F")" "[... diff summary shortened by ABP ...]"
    # Cut on a character boundary: still valid UTF-8.
    perl -MEncode -e 'local $/; my $b = <STDIN>; Encode::decode("UTF-8", $b, Encode::FB_CROAK); 1' < "$F"
  done
}

@test "TC-TENET-S-14: a shortened diff summary is said so in the comment" {
  pr_files "$(jq -cn '[range(0; 5) | {filename: "f\(.).tf", status: "added", additions: 1, deletions: 0, patch: "+x"}]')"
  answer "$(verdict_json needs-decision "" "" "Not covered.")"
  MAX_FILES=2 review_pr 25 "t" "b"
  has "$(cat "$W/body.md")" "The diff summary was shortened; the review saw only part of the change."
}

@test "TC-TENET-S-15: a failed PR-files fetch fails closed" {
  cat > "${STUB_DIR}/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: Server Error (HTTP 502)" >&2; exit 1
EOF
  chmod +x "${STUB_DIR}/gh"
  run step pr-summary NUMBER=9
  [ "$status" -ne 0 ]
}
