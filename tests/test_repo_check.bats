#!/usr/bin/env bats
# test_repo_check.bats — Security tests for abp-central/actions/repo-check/repo-check.sh
#
# The repo property gate runs first in every central module
# workflow job. Validates that it passes a governed module repo and FAILS CLOSED when:
#   - the name isn't a module name
#   - tier is missing or isn't exactly "protected"
#   - a module rule on main is missing or weaker (review, checks, types, path rule)
#   - branch creation isn't locked (module-no-feature-branches)
#   - the release-tag lock is missing (publication, CHECK_TAGS=true)
#   - the rules come from anywhere but the org's own rulesets, or the owner isn't the org
#   - any API call errors or returns something unparseable
# and that public repos aren't required to have the push-ruleset path rule.
#
# Run: bats tests/test_repo_check.bats
# Requires: bats-core, jq

ACTION_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/repo-check" && pwd)"
SCRIPT="${ACTION_DIR}/repo-check.sh"

# The org the gate expects, read from expected-rules.json.
ORG="$(jq -r .org "${ACTION_DIR}/expected-rules.json")"
S='"ruleset_source_type":"Organization","ruleset_source":"'"${ORG}"'"'

# Live-shaped responses (a module repo, 2026-11-25).
PROPS_OK='[{"property_name":"tier","value":"protected"}]'
REPO_PRIVATE='{"name":"terraform-aws-foo","visibility":"private"}'
RULES_OK='[
 {"type":"deletion","ruleset_id":1,'"$S"'},
 {"type":"non_fast_forward","ruleset_id":1,'"$S"'},
 {"type":"pull_request","ruleset_id":2,'"$S"',"parameters":{"require_code_owner_review":true,"required_approving_review_count":1}},
 {"type":"required_status_checks","ruleset_id":3,'"$S"',"parameters":{"required_status_checks":[{"context":"static-tests / Static Tests"}]}},
 {"type":"required_status_checks","ruleset_id":4,'"$S"',"parameters":{"required_status_checks":[{"context":"functional-tests / Functional Tests"}]}},
 {"type":"file_path_restriction","ruleset_id":5,'"$S"',"parameters":{"restricted_file_paths":[".github/**/*",".github/CODEOWNERS","CODEOWNERS","docs/CODEOWNERS"]}}
]'
PROBE_OK='[{"type":"creation",'"$S"'},{"type":"file_path_restriction",'"$S"'}]'
TAGS_LIST_OK='[{"id":7,"target":"tag","enforcement":"active","source_type":"Organization","source":"'"${ORG}"'"},{"id":8,"target":"tag","enforcement":"evaluate","source_type":"Organization","source":"'"${ORG}"'"}]'
TAG_RULESET_OK='{"id":7,"rules":[{"type":"creation"},{"type":"update"},{"type":"deletion"}]}'

setup() {
  STUB_DIR="$(mktemp -d)"
  FIX="${STUB_DIR}/fixtures"
  mkdir -p "$FIX"
  export PATH="${STUB_DIR}:${PATH}"
  export REPO="${ORG}/terraform-aws-foo" GH_TOKEN="fake" ACTION_PATH="$ACTION_DIR"
  export CHECK_TAGS="false"
  unset GITHUB_STEP_SUMMARY
  fixture props "$PROPS_OK"
  fixture repo "$REPO_PRIVATE"
  fixture rules "$RULES_OK"
  fixture probe "$PROBE_OK"
  fixture tagslist "$TAGS_LIST_OK"
  fixture tag7 "$TAG_RULESET_OK"
  # gh stub: `gh api <path>` -> the fixture for that path; a fixture named <key>.fail
  # makes that call exit 1 (API error). Unknown paths fail, so a new call needs a fixture.
  cat > "${STUB_DIR}/gh" <<EOF
#!/usr/bin/env bash
case "\$2" in
  */properties/values) key=props ;;
  */rules/branches/main*) key=rules ;;
  */rules/branches/abp-canary-feature-probe) key=probe ;;
  */rulesets\?targets=tag*) key=tagslist ;;
  */rulesets/7) key=tag7 ;;
  */rulesets/9) key=tag9 ;;
  repos/*/*) key=repo ;;
  *) echo "unexpected gh call: \$*" >&2; exit 2 ;;
esac
if [ -f "${FIX}/\${key}.fail" ]; then echo "HTTP 403: Resource not accessible" >&2; exit 1; fi
cat "${FIX}/\${key}"
EOF
  chmod +x "${STUB_DIR}/gh"
}

teardown() { rm -rf "${STUB_DIR}"; }

fixture() { printf '%s' "$2" > "${FIX}/$1"; }
rules_without() { fixture rules "$(jq -c --arg t "$1" '[.[] | select(.type != $t)]' <<<"$RULES_OK")"; }

# ── Pass ─────────────────────────────────────────────────────────────────────

@test "TC-REPO-01: governed private module repo passes" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "repo-check: PASS (terraform-aws-foo: tier=protected; main rules in force; branch creation locked; private)" ]]
}

@test "TC-REPO-02: publication (CHECK_TAGS=true) passes with the tag lock; evaluate-mode ruleset ignored" {
  export CHECK_TAGS="true"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "release tags locked" ]]
}

@test "TC-REPO-03: public repo passes without the push-ruleset path rule" {
  fixture repo '{"visibility":"public"}'
  rules_without file_path_restriction
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "public" ]]
}

@test "TC-REPO-04: PASS line is written to the Job Summary" {
  export GITHUB_STEP_SUMMARY="${STUB_DIR}/summary"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "repo-check: PASS" "$GITHUB_STEP_SUMMARY"
}

# ── 1. Name ──────────────────────────────────────────────────────────────────

@test "TC-REPO-10: non-module repo name fails before any API call" {
  export REPO="${ORG}/abp-central"
  rm -f "${FIX}"/*   # any API call would now fail differently
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "'abp-central' is not a module repo name" ]]
}

@test "TC-REPO-11: name over 48 characters fails" {
  export REPO="${ORG}/terraform-aws-$(printf 'a%.0s' {1..40})"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "not a module repo name" ]]
}

@test "TC-REPO-12: uppercase / dotted name fails" {
  export REPO="${ORG}/terraform-aws-Foo.bar"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

# ── 2. tier ──────────────────────────────────────────────────────────────────

@test "TC-REPO-20: tier unset fails" {
  fixture props '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "tier is '<unset>', expected 'protected'" ]]
}

@test "TC-REPO-21: tier=bootstrap fails" {
  fixture props '[{"property_name":"tier","value":"bootstrap"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "tier is 'bootstrap'" ]]
}

@test "TC-REPO-22: tier with a lookalike value fails (exact match only)" {
  fixture props '[{"property_name":"tier","value":"protected "}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-23: another property called protected doesn't count" {
  fixture props '[{"property_name":"allow_destroy","value":"protected"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

# ── 3. Rules on main ─────────────────────────────────────────────────────────

@test "TC-REPO-30: no pull_request rule fails" {
  rules_without pull_request
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "no pull_request rule" ]]
}

@test "TC-REPO-31: code-owner review not required fails" {
  fixture rules "$(jq -c 'map(if .type == "pull_request" then .parameters.require_code_owner_review = false else . end)' <<<"$RULES_OK")"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "code-owner review not required" ]]
}

@test "TC-REPO-32: zero approvals fails" {
  fixture rules "$(jq -c 'map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)' <<<"$RULES_OK")"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "0 approvals < 1" ]]
}

@test "TC-REPO-33: missing required check fails and names it" {
  fixture rules "$(jq -c '[.[] | select(.ruleset_id != 4)]' <<<"$RULES_OK")"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "required_status_checks missing functional-tests / Functional Tests" ]]
}

@test "TC-REPO-34: missing deletion rule fails" {
  rules_without deletion
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "rule types missing deletion" ]]
}

@test "TC-REPO-35: private repo without the path rule fails" {
  rules_without file_path_restriction
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "file_path_restriction missing" ]]
}

@test "TC-REPO-36: internal repo also needs the path rule" {
  fixture repo '{"visibility":"internal"}'
  rules_without file_path_restriction
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-37: no rules at all (rulesets disabled / evaluate) lists every finding" {
  fixture rules '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "no pull_request rule" ]]
  [[ "$output" =~ "rule types missing deletion, non_fast_forward" ]]
}

# ── 4. Tags ──────────────────────────────────────────────────────────────────

@test "TC-REPO-40: publication fails when the only tag ruleset is in evaluate mode" {
  export CHECK_TAGS="true"
  fixture tagslist '[{"id":7,"target":"tag","enforcement":"evaluate"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "release tags not locked" ]]
}

@test "TC-REPO-41: publication fails when the tag ruleset lacks deletion" {
  export CHECK_TAGS="true"
  fixture tag7 '{"id":7,"rules":[{"type":"creation"},{"type":"update"}]}'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "lack: deletion" ]]
}

@test "TC-REPO-42: tags aren't checked unless CHECK_TAGS=true" {
  fixture tagslist '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

# ── Fail closed ──────────────────────────────────────────────────────────────

@test "TC-REPO-50: properties API error fails closed and shows the error" {
  touch "${FIX}/props.fail"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "::error::repo-check FAILED" ]]
  [[ "$output" =~ "HTTP 403" ]]
}

@test "TC-REPO-51: rules API error fails closed" {
  touch "${FIX}/rules.fail"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-52: non-JSON response fails closed" {
  fixture rules 'not json'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "returned non-JSON" ]]
}

@test "TC-REPO-53: rules response that isn't a list fails closed" {
  fixture rules '{"message":"Not Found"}'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-54: missing visibility fails closed" {
  fixture repo '{}'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "can't read the repo visibility" ]]
}

@test "TC-REPO-55: tag ruleset detail error fails closed" {
  export CHECK_TAGS="true"
  touch "${FIX}/tag7.fail"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-56: FAIL is written to the Job Summary" {
  export GITHUB_STEP_SUMMARY="${STUB_DIR}/summary"
  fixture props '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  grep -q "repo-check: \*\*FAIL\*\*" "$GITHUB_STEP_SUMMARY"
}

# ── Edge cases: owner, rule source, branch creation, edge shapes ───────

@test "TC-REPO-13: repo in another org fails" {
  export REPO="someone-else/terraform-aws-foo"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "is not the platform org" ]]
}

@test "TC-REPO-38: rules from a repo-level ruleset don't count" {
  fixture rules "$(jq -c 'map(.ruleset_source_type = "Repository" | .ruleset_source = "x/terraform-aws-foo")' <<<"$RULES_OK")"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "no pull_request rule" ]]
}

@test "TC-REPO-39: rules from another org's rulesets don't count" {
  fixture rules "$(jq -c 'map(.ruleset_source = "other-org")' <<<"$RULES_OK")"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-60: branch creation not locked fails (private repo)" {
  fixture probe '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "branch creation isn't locked" ]]
}

@test "TC-REPO-61: public repo without the branch-creation lock fails (its only .github protection)" {
  fixture repo '{"visibility":"public"}'
  rules_without file_path_restriction
  fixture probe '[{"type":"file_path_restriction",'"$S"'}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "branch creation isn't locked" ]]
}

@test "TC-REPO-62: creation rule from a repo-level ruleset doesn't count" {
  fixture probe '[{"type":"creation","ruleset_source_type":"Repository","ruleset_source":"x"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-43: tag rule types split across two org rulesets pass" {
  export CHECK_TAGS="true"
  fixture tagslist '[{"id":7,"target":"tag","enforcement":"active","source_type":"Organization","source":"'"${ORG}"'"},{"id":9,"target":"tag","enforcement":"active","source_type":"Organization","source":"'"${ORG}"'"}]'
  fixture tag7 '{"id":7,"rules":[{"type":"creation"},{"type":"update"}]}'
  fixture tag9 '{"id":9,"rules":[{"type":"deletion"}]}'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "TC-REPO-44: a repo-level tag ruleset doesn't count" {
  export CHECK_TAGS="true"
  fixture tagslist '[{"id":7,"target":"tag","enforcement":"active","source_type":"Repository","source":"x/terraform-aws-foo"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "release tags not locked" ]]
}

@test "TC-REPO-45: tag list that isn't a list fails closed" {
  export CHECK_TAGS="true"
  fixture tagslist '{"message":"Not Found"}'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-46: CHECK_TAGS other than 'true' doesn't check tags" {
  export CHECK_TAGS="yes"
  fixture tagslist '[]'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "TC-REPO-47: non-numeric ruleset id fails closed" {
  export CHECK_TAGS="true"
  fixture tagslist '[{"id":"7;rm","target":"tag","enforcement":"active","source_type":"Organization","source":"'"${ORG}"'"}]'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "unexpected ruleset id" ]]
}

@test "TC-REPO-24: properties API returning an object fails closed" {
  fixture props '{"message":"Not Found"}'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-25: properties API returning null fails closed" {
  fixture props 'null'
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "TC-REPO-57: a gh warning on stderr doesn't corrupt a good response" {
  cat > "${STUB_DIR}/gh.real" < "${STUB_DIR}/gh"
  chmod +x "${STUB_DIR}/gh.real"
  printf '#!/usr/bin/env bash\necho "warning: gh is out of date" >&2\nexec "%s/gh.real" "$@"\n' "${STUB_DIR}" > "${STUB_DIR}/gh"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}
