#!/usr/bin/env bash
# fetch-tenets.sh: fetch TENETS.md from the DEFAULT BRANCH through the API, and parse it.
#
# Never from the PR head, and never from a checkout (the reviewer checks nothing out): a PR
# can't edit TENETS.md to make itself `aligned`.
#
#   tenets_state=ok        $OUT_DIR/TENETS.md and $OUT_DIR/tenets.json ([{id, title, text}])
#   tenets_state=none      no TENETS.md on the default branch (HTTP 404): no model call
#   tenets_state=unusable  larger than MAX_TENETS_BYTES, or no "### <ID> — <title>" heading
#
# A tenet is a "### <ID> — <title>" heading (ID: 1-3 capitals and 1-3 digits, e.g. M1, MB2,
# F14) and its text runs to the next "##"/"###" heading or the baseline end marker.
#
# Env: GH_TOKEN, REPO, DEFAULT_BRANCH, OUT_DIR. Optional MAX_TENETS_BYTES (default 40000).
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

MAX_TENETS_BYTES="${MAX_TENETS_BYTES:-40000}"
valid_repo "${REPO:-}" || die "invalid repository"
valid_branch "${DEFAULT_BRANCH:-}" || die "invalid default branch"
valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"

RAW="${OUT_DIR}/TENETS.md"
ERR="${OUT_DIR}/tenets.err"
if ! gh api -H "Accept: application/vnd.github.raw+json" \
     "repos/${REPO}/contents/TENETS.md?ref=${DEFAULT_BRANCH}" > "$RAW" 2> "$ERR"; then
  if grep -q 'HTTP 404' "$ERR"; then
    rm -f "$RAW"
    # A 404 also hides a repo the token can't see (e.g. the App isn't installed on it); only a
    # visible repo without the file is "no TENETS.md".
    gh api "repos/${REPO}" --jq '.full_name' > /dev/null 2>&1 \
      || die "TENETS.md returned 404 and the repository itself isn't visible to the token"
    echo "No TENETS.md on ${DEFAULT_BRANCH}."
    out tenets_state none
    exit 0
  fi
  die "fetching TENETS.md from ${DEFAULT_BRANCH} failed"
fi

BYTES=$(wc -c < "$RAW" | tr -d ' ')
if [ "$BYTES" -gt "$MAX_TENETS_BYTES" ]; then
  echo "TENETS.md is ${BYTES} bytes (cap ${MAX_TENETS_BYTES}): no review."
  out tenets_state unusable
  exit 0
fi

perl -CSD -Mutf8 -ne '
  BEGIN { our @t; our $cur; }
  if (/^###\s+([A-Z]{1,3}[0-9]{1,3})\s+\x{2014}\s+(.*?)\s*$/) {
    push @t, $cur if $cur; $cur = { id => $1, title => $2, text => $_ }; next;
  }
  if (/^##\s/ || /^###\s/ || /^<!--\s*baseline:end/) { push @t, $cur if $cur; $cur = undef; next; }
  $cur->{text} .= $_ if $cur;
  END {
    push @t, $cur if $cur;
    use JSON::PP; my $j = JSON::PP->new->canonical->utf8(0);
    print $j->encode([ map { { id => $_->{id}, title => $_->{title}, text => $_->{text} } } @t ]), "\n";
  }
' "$RAW" > "${OUT_DIR}/tenets.json" || die "parsing TENETS.md failed"

COUNT=$(jq 'length' "${OUT_DIR}/tenets.json")
DUPES=$(jq '[.[].id] | length - (unique | length)' "${OUT_DIR}/tenets.json")
if [ "$COUNT" -eq 0 ] || [ "$DUPES" -ne 0 ]; then
  echo "TENETS.md has ${COUNT} tenet heading(s), ${DUPES} duplicate ID(s): no review."
  out tenets_state unusable
  exit 0
fi
echo "TENETS.md from ${DEFAULT_BRANCH}: ${BYTES} bytes, ${COUNT} tenets ($(jq -r '[.[].id] | join(", ")' "${OUT_DIR}/tenets.json"))."
out tenets_state ok
