#!/usr/bin/env bash
# tenet: F2
#
# app-token-scope: GitHub App tokens are scoped (framework tenet F2).
#
# Every step that uses actions/create-github-app-token is repo-scoped and sets at least one
# `permission-*`. Repo-scoped means `repositories:` is set, or neither `owner:` nor
# `repositories:` is set: the action then scopes the token to the current repository only.
# `owner:` without `repositories:` is org-wide. The one exception is an org-wide token for org management: the step carries
# `# zizmor: ignore[github-app]` AND a written reason, either as text after the ignore on the
# same line or in the comment block directly above the step. The exception waives both
# `repositories:` and `permission-*`.
#
# zizmor's `github-app` audit also fails the unscoped token. This check overlaps it on purpose:
# only a check that finds the exceptions can require a reason on them.
#
# Scans .github/workflows/*.yml and every composite action (action.yml / action.yaml).
# Copied verbatim into abp-central and abp-bootstrap (see lib.sh).
#
#   checks/app-token-scope.sh <repo-root>
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib.sh
. "$HERE/../lib.sh"

ROOT=${1:-.}
TENET=F2
ID=app-token-scope

# Every step in the file (jobs and composite actions), in file order, with its line.
# Note: in yq 4.54, `A or (B | not)` evaluates wrongly; use `B == false` (fixture ATS-02).
STEPS='explode(.) | [.. | select(tag == "!!map" and has("steps")) | .steps | select(tag == "!!seq") | .[] | {
  "l": line,
  "token": ((.uses // "") | test("(?i)^actions/create-github-app-token(/|@)")),
  "repos": ((.with // {}) | ((has("repositories") and ((.repositories // "") | tostring | test("\\S"))) or (has("owner") == false))),
  "perms": ((.with // {}) | to_entries | map(select(.key | test("^permission-"))) | length)
}]'

# Is there a reason for the ignore on step lines [$1, $2] of file $3?
#   - text after `ignore[...github-app...]` on the ignore line, or
#   - a non-empty comment block directly above the step's first line.
has_ignore_with_reason() {
  local start=$1 end=$2 file=$3
  local ignore_line after above
  ignore_line=$(awk -v s="$start" -v e="$end" 'NR >= s && NR <= e && /zizmor: *ignore\[[^]]*github-app[^]]*\]/ { print; exit }' "$file")
  [ -n "$ignore_line" ] || return 2
  after=$(printf '%s\n' "$ignore_line" | sed -E 's/.*zizmor: *ignore\[[^]]*\]//; s/^[[:space:]#:,;.-]*//')
  [ -n "$after" ] && return 0
  above=$(awk -v s="$start" '
    { line[NR] = $0 }
    END {
      text = ""
      for (i = s - 1; i >= 1; i--) {
        if (line[i] ~ /^[[:space:]]*#/) {
          t = line[i]; sub(/^[[:space:]]*#+[[:space:]]*/, "", t)
          if (t !~ /^zizmor:/) text = text t
        } else break
      }
      print text
    }' "$file")
  [ -n "$above" ] && return 0
  return 1
}

files() {
  fitness_workflow_files "$ROOT"
  find "$ROOT" \( -name .git -o -name node_modules -o -name .terraform \) -prune -o \
    -type f \( -name action.yml -o -name action.yaml \) -print | LC_ALL=C sort
}

SCANNED=0
while IFS= read -r f; do
  SCANNED=$((SCANNED + 1))
  rel=$(fitness_rel "$ROOT" "$f")
  total=$(wc -l < "$f" | tr -d ' ')
  if ! steps=$(yq -o json -I0 "$STEPS" "$f" 2>/dev/null); then
    fitness_fail "$TENET" "$ID" "$rel" 1 "can't parse the YAML"
    continue
  fi
  # Each step runs to the line before the next step (or the end of the file).
  # Capture first, so a jq failure fails closed (process substitution would hide it).
  if ! tokens=$(jq -r --argjson total "$total" '
      sort_by(.l) as $s
      | range(0; $s | length) as $i
      | $s[$i] | select(.token)
      | [ .l, (if $i + 1 < ($s | length) then $s[$i + 1].l - 1 else $total end), .repos, .perms ]
      | @tsv' <<<"$steps"); then
    fitness_fail "$TENET" "$ID" "$rel" 1 "internal error: the check's jq rules failed"
    continue
  fi
  while IFS=$'\t' read -r start end repos perms; do
    [ -n "${start:-}" ] || continue
    if [ "$repos" = "true" ] && [ "$perms" -gt 0 ]; then
      continue
    fi
    missing=""
    [ "$repos" = "true" ] || missing="repositories (owner: makes it org-wide)"
    [ "$perms" -gt 0 ] || missing="${missing:+$missing and }permission-*"
    has_ignore_with_reason "$start" "$end" "$f"
    case $? in
      0) ;;
      1) fitness_fail "$TENET" "$ID" "$rel" "$start" "App token without $missing has zizmor: ignore[github-app] but no written reason (after the ignore, or in the comment block above the step)" ;;
      *) fitness_fail "$TENET" "$ID" "$rel" "$start" "App token without $missing: scope it, or for org management add zizmor: ignore[github-app] with a reason" ;;
    esac
  done <<<"$tokens"
done < <(files)

# Fail closed on nothing to scan (a wrong root, or the workflows moved).
[ "$SCANNED" -gt 0 ] || fitness_fail "$TENET" "$ID" "." 1 "no workflow or composite action files under $ROOT; nothing to verify"

fitness_exit
