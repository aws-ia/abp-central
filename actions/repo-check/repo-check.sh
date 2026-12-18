#!/usr/bin/env bash
# repo-check.sh — Repo property gate for every central module workflow job
#. Fails the job unless the repo is a governed module repo:
#   1. the name is a module name (^terraform-aws-[a-z0-9-]+$, <= 48 chars);
#   2. its custom property tier is exactly "protected" (what the module org rulesets target);
#   3. the module rules are in force on main, and branch creation is locked (fork-only:
#      on public repos it's what protects .github, since push rulesets don't apply there);
#   4. CHECK_TAGS=true (publication): the release-tag lock is in force.
# Only active rules from the org's own rulesets count (ruleset source = the expected org),
# so a repo admin can't satisfy the gate with a repo-level ruleset, and the repo's owner
# must be that org.
# Fail-closed: any API error, missing field or unparseable response fails the job.
# Everything is read from the GitHub REST API with the job's own token (Metadata: read);
# nothing comes from the caller or the event payload.
#
# Called through the composite action actions/repo-check (action.yml).
# Tests: abp-central/tests/test_repo_check.bats — re-run after any change to this file.
#
# Required env vars:
#   REPO         — github.repository (owner/repo)
#   GH_TOKEN     — github.token
#   ACTION_PATH  — github.action_path (for expected-rules.json)
# Optional:
#   CHECK_TAGS   — "true" to also require the release-tag lock (default "false")

set -euo pipefail

EXPECTED="${ACTION_PATH:?ACTION_PATH not set}/expected-rules.json"
CHECK_TAGS="${CHECK_TAGS:-false}"

fail() {
  echo "::error::repo-check FAILED for ${REPO:-<unset>}: $1. Central workflows run only for governed module repos; ask an ABP platform administrator to onboard this repo or restore its settings."
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "repo-check: **FAIL** — $1" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

# Every API call goes through here, in the main shell (not $(...)), so fail() exits the
# script and its ::error:: line reaches the log. A non-zero exit or a non-JSON body fails
# closed. The body is left in API_OUT.
# stderr goes to its own file, so a gh warning can't corrupt a good JSON body.
# per_page=100 without pagination: a truncated list can only cause a false FAIL, never a PASS.
API_OUT=""
API_ERR=$(mktemp)
trap 'rm -f "$API_ERR"' EXIT
api() {
  if ! API_OUT=$(gh api "$1" 2>"$API_ERR"); then
    fail "GET $1 failed: $(head -c 200 "$API_ERR")"
  fi
  if ! jq -e . >/dev/null 2>&1 <<<"$API_OUT"; then
    fail "GET $1 returned non-JSON"
  fi
}

[ -f "$EXPECTED" ] || fail "expected-rules.json missing at ${EXPECTED}"
[ -n "${REPO:-}" ] || fail "REPO not set"

# ── 1. Module name and owner ─────────────────────────────────────────────────
ORG=$(jq -r '.org' "$EXPECTED")
OWNER="${REPO%%/*}"
NAME="${REPO#*/}"
[ "$OWNER" = "$ORG" ] || fail "repo owner '${OWNER}' is not the platform org '${ORG}'"
if ! [[ "$NAME" =~ ^terraform-aws-[a-z0-9-]+$ ]] || [ "${#NAME}" -gt 48 ]; then
  fail "'${NAME}' is not a module repo name (^terraform-aws-[a-z0-9-]+\$, at most 48 characters)"
fi

# ── 2. tier property ─────────────────────────────────────────────────────────
WANT_TIER=$(jq -r '.tier' "$EXPECTED")
api "repos/${REPO}/properties/values"
PROPS=$API_OUT
TIER=$(jq -r '[.[] | select(.property_name == "tier") | .value] | first // "" | if type == "string" then . else tostring end' <<<"$PROPS") \
  || fail "can't read the tier property"
[ "$TIER" = "$WANT_TIER" ] || fail "custom property tier is '${TIER:-<unset>}', expected '${WANT_TIER}'"

# ── 3. Rules in force on main ────────────────────────────────────────────────
api "repos/${REPO}"
VISIBILITY=$(jq -r '.visibility // ""' <<<"$API_OUT")
[ -n "$VISIBILITY" ] || fail "can't read the repo visibility"
api "repos/${REPO}/rules/branches/main?per_page=100"
# Keep only active rules from the org's own rulesets.
RULES=$(jq -c --arg org "$ORG" 'if type == "array" then [.[] | select(.ruleset_source_type == "Organization" and .ruleset_source == $org)] else . end' <<<"$API_OUT") \
  || fail "can't read the main rules"

# Same comparison as the platform's security canary. Prints one finding per line.
FINDINGS=$(jq -r --argjson exp "$(jq '.main' "$EXPECTED")" --arg vis "$VISIBILITY" '
  if type != "array" then "rules response is not a list" else
  . as $rules
  | ([$rules[] | select(.type == "pull_request") | .parameters // {}]) as $prs
  | ([$rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks // [] | .[].context]) as $ctx
  | ([$rules[] | select(.type == "file_path_restriction") | .parameters.restricted_file_paths // [] | .[]]) as $paths
  | ([$rules[] | .type]) as $types
  | [
      (if ($prs | length) == 0 then "no pull_request rule"
       else
         (if $exp.code_owner_review and ([$prs[] | .require_code_owner_review == true] | any | not)
          then "pull_request: code-owner review not required" else empty end),
         (([$prs[] | .required_approving_review_count // 0] | max) as $n
          | if $n < $exp.min_approvals then "pull_request: \($n) approvals < \($exp.min_approvals)" else empty end)
       end),
      ([$exp.status_checks[] | select(. as $c | $ctx | index($c) | not)]
       | if length > 0 then "required_status_checks missing \(join(", "))" else empty end),
      ([$exp.rule_types[] | select(. as $t | $types | index($t) | not)]
       | if length > 0 then "rule types missing \(join(", "))" else empty end),
      (if $vis == "public" then empty
       else [$exp.paths_unless_public[] | select(. as $p | $paths | index($p) | not)]
            | if length > 0 then "file_path_restriction missing \(join(", "))" else empty end
       end)
    ] | .[]
  end' <<<"$RULES") || fail "can't evaluate the main rules"
if [ -n "$FINDINGS" ]; then
  fail "module rules not in force on main ($(paste -sd ';' - <<<"$FINDINGS" | sed 's/;/; /g'))"
fi

# Branch creation locked (module-no-feature-branches): rules for a branch name that never
# exists, the same probe as canary C2.
PROBE=$(jq -r '.feature_branch_probe' "$EXPECTED")
api "repos/${REPO}/rules/branches/${PROBE}"
MISSING=$(jq -r --arg org "$ORG" --argjson exp "$(jq '.feature_branch_rule_types' "$EXPECTED")" '
  if type != "array" then error("not a list") else
  [.[] | select(.ruleset_source_type == "Organization" and .ruleset_source == $org) | .type] as $have
  | [$exp[] | select(. as $t | $have | index($t) | not)] | join(", ") end' <<<"$API_OUT") \
  || fail "can't read the feature-branch rules"
[ -z "$MISSING" ] || fail "branch creation isn't locked (missing on other branches: ${MISSING}; module-no-feature-branches)"

# ── 4. Release-tag lock (publication) ────────────────────────────────────────
TAGS_NOTE=""
if [ "$CHECK_TAGS" = "true" ]; then
  api "repos/${REPO}/rulesets?targets=tag&includes_parents=true&per_page=100"
  LISTED=$API_OUT
  IDS=$(jq -r --arg org "$ORG" 'if type == "array" then .[] | select(.target == "tag" and .enforcement == "active" and .source_type == "Organization" and .source == $org) | .id else error("not a list") end' <<<"$LISTED") \
    || fail "can't read the tag rulesets"
  TAG_TYPES=""
  for id in $IDS; do
    [[ "$id" =~ ^[0-9]+$ ]] || fail "unexpected ruleset id '${id}'"
    api "repos/${REPO}/rulesets/${id}"
    TAG_TYPES+=$(jq -r '.rules // [] | .[].type' <<<"$API_OUT")$'\n'
  done
  MISSING=$(jq -r -n --argjson exp "$(jq '.tag_rule_types' "$EXPECTED")" --arg have "$TAG_TYPES" \
    '($have | split("\n")) as $h | [$exp[] | select(. as $t | $h | index($t) | not)] | join(", ")')
  [ -z "$MISSING" ] || fail "release tags not locked (active tag rulesets lack: ${MISSING})"
  TAGS_NOTE="; release tags locked"
fi

MSG="repo-check: PASS (${NAME}: tier=${TIER}; main rules in force; branch creation locked; ${VISIBILITY}${TAGS_NOTE})"
echo "$MSG"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "$MSG" >> "$GITHUB_STEP_SUMMARY"
fi
