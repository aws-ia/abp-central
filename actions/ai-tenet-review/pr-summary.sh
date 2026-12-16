#!/usr/bin/env bash
# pr-summary.sh: a PR's diff summary, from the API only (no checkout of PR code).
#
# Writes $OUT_DIR/diff-summary.txt: one "== <status> <path> (+A/-D)" line per changed file,
# followed by that file's patch, for at most MAX_FILES files and MAX_SUMMARY_BYTES bytes. The
# text is untrusted; actions/ai-context nonce-wraps it.
#
# Outputs: tenets_changed (true when the PR changes TENETS.md), diff_cut (true when files or
# bytes were left out).
#
# Env: GH_TOKEN, REPO, NUMBER, OUT_DIR. Optional MAX_FILES (300), MAX_SUMMARY_BYTES (30000).
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

MAX_FILES="${MAX_FILES:-300}"
MAX_SUMMARY_BYTES="${MAX_SUMMARY_BYTES:-30000}"
valid_repo "${REPO:-}" || die "invalid repository"
valid_number "${NUMBER:-}" || die "invalid PR number"
valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"

FILES="${OUT_DIR}/pr-files.ndjson"
gh api --paginate "repos/${REPO}/pulls/${NUMBER}/files?per_page=100" \
  --jq '.[] | {filename: (.filename // ""), previous: (.previous_filename // ""), status: (.status // ""), additions: (.additions // 0), deletions: (.deletions // 0), patch: (.patch // "")}' \
  > "$FILES" 2> "${OUT_DIR}/pr-files.err" || die "fetching the PR's files failed"

TOTAL=$(jq -s length "$FILES") || die "parsing the PR's files failed"
TENETS_CHANGED=$(jq -s -r 'any(.[]; .filename == "TENETS.md" or .previous == "TENETS.md")' "$FILES")

SUMMARY_FILE="${OUT_DIR}/diff-summary.txt"
jq -s -r --argjson max "$MAX_FILES" '
  .[:$max][] | "== \(.status) \(.filename)\(if .previous != "" then " (from \(.previous))" else "" end) (+\(.additions)/-\(.deletions))\n\(.patch)\n"
' "$FILES" > "$SUMMARY_FILE"

CUT=false
if [ "$TOTAL" -gt "$MAX_FILES" ]; then
  CUT=true
  printf '[... %s more changed files not shown ...]\n' "$((TOTAL - MAX_FILES))" >> "$SUMMARY_FILE"
fi
BYTES=$(wc -c < "$SUMMARY_FILE" | tr -d ' ')
if [ "$BYTES" -gt "$MAX_SUMMARY_BYTES" ]; then
  CUT=true
  # Cut on a UTF-8 character boundary, with a fixed notice (counted in the cap).
  MAXB="$MAX_SUMMARY_BYTES" perl -0777 -i -pe '
    my $note = "\n[... diff summary shortened by ABP ...]\n";
    $_ = substr($_, 0, $ENV{MAXB} - length($note));
    s/(?:[\xC0-\xDF]|[\xE0-\xEF][\x80-\xBF]?|[\xF0-\xF7][\x80-\xBF]{0,2})\z//;
    $_ .= $note;
  ' "$SUMMARY_FILE"
fi

echo "PR diff summary: ${TOTAL} file(s), $(wc -c < "$SUMMARY_FILE" | tr -d ' ') bytes, cut=${CUT}, TENETS.md changed=${TENETS_CHANGED}."
out diff_summary_file "$SUMMARY_FILE"
out tenets_changed "$TENETS_CHANGED"
out diff_cut "$CUT"
