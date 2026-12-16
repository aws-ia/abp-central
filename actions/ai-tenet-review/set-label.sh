#!/usr/bin/env bash
# set-label.sh: set the verdict (or override) label, from code. The model never sets it.
#
#   LABEL=vision:<verdict>  replaces the issue's whole label set in ONE call (PUT): its current
#                           labels minus the three verdict labels, plus LABEL. A re-run can change
#                           the verdict; vision:override and every other label stay.
#   LABEL=vision:override   adds it (the override job)
# Any other LABEL fails.
#
# One PUT, not add-then-remove: two reviews of the same issue by different actors may run at
# the same time (their concurrency groups are per actor), and add/remove steps could interleave
# into zero or two verdict labels. With a single PUT the last writer wins, and exactly one
# verdict label remains. A label someone adds in the gap between the read and
# the PUT (well under a second) would be dropped.
#
# Env: GH_TOKEN (Claude App token), REPO, NUMBER, LABEL.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_repo "${REPO:-}" || die "invalid repository"
valid_number "${NUMBER:-}" || die "invalid number"
case " ${VERDICT_LABELS} ${OVERRIDE_LABEL} " in
  *" ${LABEL:-<none>} "*) ;;
  *) die "label is not one of: ${VERDICT_LABELS} ${OVERRIDE_LABEL}" ;;
esac

if [ "$LABEL" = "$OVERRIDE_LABEL" ]; then
  gh api --method POST "repos/${REPO}/issues/${NUMBER}/labels" -f "labels[]=${LABEL}" > /dev/null \
    || die "adding ${LABEL} failed"
  echo "Added label ${LABEL} on #${NUMBER}."
else
  CURRENT=$(gh api --paginate "repos/${REPO}/issues/${NUMBER}/labels?per_page=100" --jq '.[].name') \
    || die "reading the labels failed"
  printf '%s\n' "$CURRENT" \
    | jq -R -s --arg new "$LABEL" --arg verdicts "$VERDICT_LABELS" '
        ($verdicts | split(" ")) as $v
        | {labels: ((split("\n") | map(select(. != "" and (IN($v[]) | not)))) + [$new])}' \
    | gh api --method PUT "repos/${REPO}/issues/${NUMBER}/labels" --input - > /dev/null \
    || die "setting ${LABEL} failed"
  echo "Set the verdict label ${LABEL} on #${NUMBER} (other verdict labels removed, all else kept)."
fi
summary "- **Label:** \`${LABEL}\`"
