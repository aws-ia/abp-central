#!/usr/bin/env bash
# check-release-gate.sh: may this run create or move this release tag, and to which commit.
#
#   scripts/check-release-gate.sh
#
# Why (tenets F1, F11): the
# module roles trust the central workflows at the floating major tag (refs/tags/v1), so whoever
# moves it decides what code gets credentials in every module account. release-tag.yml is the
# only way to move it: a second admin approves in the `release` environment, and this script runs
# before any credential. It fails closed on anything it can't read:
#
#   1. Actor: ACTOR (github.actor) and TRIGGERING_ACTOR (github.triggering_actor, differs on a
#      re-run) have the admin role on REPO (`.role_name`; `.permission` reports maintain as write).
#   2. Environment: ENVIRONMENT has a required-reviewers rule naming ADMIN_TEAM with self-review
#      blocked, and deploys only from protected branches or a custom policy of `main` alone.
#      GitHub creates a missing environment on first use WITHOUT protection, so this is proven.
#   3. Tag: a major tag (^v[0-9]+$, floating, may be created or moved) or an exact version
#      (^v[0-9]+.[0-9]+.[0-9]+$, created once, never moved). Anything else is refused.
#   4. Target: TARGET (a full 40-hex commit SHA; empty = the head of main) is on main:
#      compare/<target>...main is `identical` or `ahead`. A rollback to an older main commit is
#      allowed, a commit that isn't on main isn't.
#
# Inputs (env): REPO, ACTOR, TRIGGERING_ACTOR, ENVIRONMENT, ADMIN_TEAM, TAG, TARGET (may be empty).
# Needs gh (GH_TOKEN = github.token with contents: read and actions: read) and jq.
# Writes to GITHUB_OUTPUT (if set): kind (major|version), action (create|move), sha, old_sha.
# Exit 0: all hold. Exit 1: a check failed, one ::error:: per reason.
set -uo pipefail

errors=()
for v in REPO ACTOR TRIGGERING_ACTOR ENVIRONMENT ADMIN_TEAM TAG; do
  [ -n "${!v:-}" ] || errors+=("$v is not set.")
done
if [ ${#errors[@]} -gt 0 ]; then
  for e in "${errors[@]}"; do echo "::error::check-release-gate: $e"; done
  exit 1
fi
TARGET="${TARGET:-}"

# 1. Actor role -----------------------------------------------------------------------------
check_actor() { # $1 label, $2 login
  local role
  role=$(gh api "repos/${REPO}/collaborators/$2/permission" --jq '.role_name // ""' 2>/dev/null || true)
  if [ "$role" != "admin" ]; then
    errors+=("$1 '$2' has role '${role:-<unreadable>}' on ${REPO}; a release needs admin.")
  fi
}
check_actor actor "$ACTOR"
[ "$TRIGGERING_ACTOR" = "$ACTOR" ] || check_actor "triggering actor" "$TRIGGERING_ACTOR"

# 2. Environment protection -----------------------------------------------------------------
if ! envjson=$(gh api "repos/${REPO}/environments/${ENVIRONMENT}" 2>/dev/null); then
  errors+=("environment '${ENVIRONMENT}' can't be read (missing, or the token lacks actions: read).")
elif ! verdict=$(jq -r --arg team "$ADMIN_TEAM" '
    ([.protection_rules[]? | select(.type == "required_reviewers")] | first) as $r
    | if $r == null then "no required-reviewers rule"
      elif ($r.prevent_self_review // false) != true then "self-review is not blocked"
      elif ([$r.reviewers[]? | select(.type == "Team" and .reviewer.slug == $team)] | length) == 0
        then "the admin team (\($team)) is not a required reviewer"
      elif (.deployment_branch_policy.protected_branches // false) == true then "ok"
      elif (.deployment_branch_policy.custom_branch_policies // false) == true then "custom"
      else "deployments are not limited to protected branches or to main" end' <<<"$envjson" 2>/dev/null); then
  errors+=("environment '${ENVIRONMENT}': the API response can't be parsed.")
elif [ "$verdict" = "custom" ]; then
  names=$(gh api "repos/${REPO}/environments/${ENVIRONMENT}/deployment-branch-policies" \
    --jq '[.branch_policies[]? | "\(.type // "branch"):\(.name)"] | sort | join(",")' 2>/dev/null || echo "<unreadable>")
  [ "$names" = "branch:main" ] \
    || errors+=("environment '${ENVIRONMENT}': its deployment policy allows '${names:-<none>}'; it must allow branch main only.")
elif [ "$verdict" != "ok" ]; then
  errors+=("environment '${ENVIRONMENT}': ${verdict}.")
fi

# 3. Tag kind and current state -------------------------------------------------------------
kind="" action="" old_sha=""
if [[ "$TAG" =~ ^v[0-9]+$ ]]; then
  kind=major
elif [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  kind=version
else
  errors+=("tag '${TAG}' is neither a major tag (v1, v2, ...) nor an exact version (v1.4.0).")
fi
if [ -n "$kind" ]; then
  # matching-refs is a prefix match and returns [] when nothing matches, so a missing tag is
  # told apart from an API failure (which fails closed).
  if ! refs=$(gh api "repos/${REPO}/git/matching-refs/tags/${TAG}" 2>/dev/null); then
    errors+=("can't read the current state of tag '${TAG}'.")
  else
    ref=$(jq -c --arg r "refs/tags/${TAG}" '[.[]? | select(.ref == $r)] | first // empty' <<<"$refs" 2>/dev/null)
    if [ -z "$ref" ]; then
      action=create
    elif [ "$kind" = version ]; then
      errors+=("exact version '${TAG}' already exists; exact versions are created once and never moved.")
    else
      action=move
      old_sha=$(jq -r '.object.sha // ""' <<<"$ref")
      if [ "$(jq -r '.object.type // ""' <<<"$ref")" = "tag" ]; then
        old_sha=$(gh api "repos/${REPO}/git/tags/${old_sha}" --jq '.object.sha' 2>/dev/null || echo "")
      fi
      [ -n "$old_sha" ] || errors+=("can't resolve the commit tag '${TAG}' points at now.")
    fi
  fi
fi

# 4. Target on main -------------------------------------------------------------------------
sha=""
if [ -z "$TARGET" ]; then
  sha=$(gh api "repos/${REPO}/commits/main" --jq '.sha' 2>/dev/null || echo "")
  [ -n "$sha" ] || errors+=("can't read the head of main.")
elif [[ ! "$TARGET" =~ ^[0-9a-f]{40}$ ]]; then
  errors+=("target '${TARGET}' must be a full 40-character commit SHA (or empty for main's head).")
else
  sha="$TARGET"
fi
if [ -n "$sha" ]; then
  status=$(gh api "repos/${REPO}/compare/${sha}...main" --jq '.status' 2>/dev/null || echo "")
  case "$status" in
    identical | ahead) ;;
    "") errors+=("can't compare ${sha} with main (unknown commit, or the API failed).") ;;
    *) errors+=("commit ${sha} is not on main (compare status '${status}').") ;;
  esac
fi

if [ ${#errors[@]} -gt 0 ]; then
  for e in "${errors[@]}"; do echo "::error::check-release-gate: $e"; done
  exit 1
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "kind=${kind}"
    echo "action=${action}"
    echo "sha=${sha}"
    echo "old_sha=${old_sha}"
  } >>"$GITHUB_OUTPUT"
fi
echo "✅ Release gate: ${ACTOR} is an admin, '${ENVIRONMENT}' requires a second admin, ${action} ${kind} tag ${TAG} -> ${sha}${old_sha:+ (was ${old_sha})}."
exit 0
