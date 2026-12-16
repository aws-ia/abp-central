#!/usr/bin/env bash
# tenet: F5
#
# ai-read-only: Claude is read-only (framework tenet F5).
#
# An AI job is any job with a step that uses anthropics/claude-code-action, or an ABP AI action
# (<org>/abp-central/actions/ai-tenet-review or .../ai-comment: the tenet reviewer calls
# Bedrock Converse from a script, without claude-code-action). In an AI job:
#   - no `contents: write`, in the workflow's or the job's permissions, or on an App token
#     (`permission-contents: write`);
#   - `pull-requests: write` / `issues: write` (or any other write) only where
#     fitness/ai-write-allowlist.json allows that scope for that workflow file;
#   - `id-token: write` is always allowed (OIDC to Bedrock);
#   - `permissions: write-all` is never allowed; the job must have explicit permissions
#     (its own, or the workflow's), and every App token it mints must set permission-*.
#
#   checks/ai-read-only.sh <repo-root>
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib.sh
. "$HERE/../lib.sh"

ROOT=${1:-.}
TENET=F5
ID=ai-read-only
ALLOWLIST="$HERE/../ai-write-allowlist.json"

# Facts per workflow, with line numbers, from yq. Lists are built with map(select(...)) |
# map({...}), never [ ... | select(...) | {...} ]: inside object construction, yq still
# emits an object when the select upstream matched nothing (found by fixture RUN-02).
# explode(.) first: YAML anchors/aliases (`permissions: *p`) would otherwise read as empty.
# Action names match case-insensitively, with sub-actions
# (anthropics/claude-code-action/base-action).
FACTS='explode(.) | {
  "wf_raw": [.permissions],
  "wf_line": (.permissions | line),
  "wf_map": (.permissions | select(tag == "!!map") // {} | to_entries | map({"k": .key, "v": .value, "l": (.value | line)})),
  "jobs": ((.jobs // {}) | to_entries | map({
    "id": .key,
    "line": (.value | line),
    "raw": [.value.permissions],
    "pline": (.value.permissions | line),
    "pmap": (.value.permissions | select(tag == "!!map") // {} | to_entries | map({"k": .key, "v": .value, "l": (.value | line)})),
    "ai": ((.value.steps // []) | map(select((.uses // "") | test("(?i)^(anthropics/claude-code-action(/|@)|[^/]+/abp-central/actions/ai-(tenet-review|comment)(/|@))"))) | length),
    "tokens": ((.value.steps // []) | map(select((.uses // "") | test("(?i)^actions/create-github-app-token(/|@)"))) | map({
      "l": line,
      "perms": ((.with // {}) | to_entries | map(select(.key | test("^permission-"))) | map({"k": (.key | sub("^permission-"; "")), "v": .value, "l": (.value | line)}))
    }))
  }))
}'

# Findings as "line<TAB>message", from jq.
RULES='
# A scope value is fine if it is literally read or none, or write where allowed: id-token
# always, an allowlisted scope (never contents). Anything else fails, including an expression
# such as ${{ inputs.level }}.
def ok($k; $v): ($v | tostring | ascii_downcase) as $x
  | ($x == "read" or $x == "none")
    or ($x == "write" and ($k == "id-token" or ($k != "contents" and ($k | IN($allow[])))));
def bad($where; $list):
  $list | map(select(ok(.k; .v) | not))
        | map({l: .l, m: "\($where) grants \(.k): \(.v) in an AI job (only read/none, or write where \($file) allows it: \($allow | join(", ") | if . == "" then "none" else . end))"});
.jobs[] | select(.ai > 0) | . as $j |
  ( if ($j.raw[0] != null) then
      ( if ($j.raw[0] | type) == "string" then
          (if $j.raw[0] == "read-all" then [] else [{l: $j.pline, m: "job \($j.id) has permissions: \($j.raw[0])"}] end)
        else bad("job \($j.id)"; $j.pmap) end )
    elif ($wf.wf_raw[0] != null) then
      ( if ($wf.wf_raw[0] | type) == "string" then
          (if $wf.wf_raw[0] == "read-all" then [] else [{l: $wf.wf_line, m: "workflow permissions: \($wf.wf_raw[0]) reach AI job \($j.id)"}] end)
        else bad("workflow permissions (AI job \($j.id))"; $wf.wf_map) end )
    else [{l: $j.line, m: "AI job \($j.id) has no explicit permissions; the default token may grant write"}]
    end )
  + ( $j.tokens | map(
        if (.perms | length) == 0 then [{l: .l, m: "App token in AI job \($j.id) sets no permission-*, so it gets every App permission"}]
        else bad("App token in AI job \($j.id)"; .perms) end ) | add // [] )
  | .[] | "\(.l)\t\(.m)"
'

SCANNED=0
while IFS= read -r wf; do
  SCANNED=$((SCANNED + 1))
  rel=$(fitness_rel "$ROOT" "$wf")
  base=$(basename "$wf")
  allow=$(jq -c --arg f "$base" '.[$f] // []' "$ALLOWLIST")
  if ! facts=$(yq -o json "$FACTS" "$wf" 2>/dev/null); then
    fitness_fail "$TENET" "$ID" "$rel" 1 "can't parse the workflow YAML"
    continue
  fi
  if ! out=$(jq -r --argjson allow "$allow" --arg file "$base" '. as $wf | '"$RULES" <<<"$facts"); then
    fitness_fail "$TENET" "$ID" "$rel" 1 "internal error: the check's jq rules failed"
    continue
  fi
  while IFS=$'\t' read -r line msg; do
    [ -n "${msg:-}" ] || continue
    fitness_fail "$TENET" "$ID" "$rel" "$line" "$msg"
  done <<<"$out"
done < <(fitness_workflow_files "$ROOT")

# Fail closed on nothing to scan (a wrong root, or the workflows moved).
[ "$SCANNED" -gt 0 ] || fitness_fail "$TENET" "$ID" "." 1 "no workflow files under $ROOT/.github/workflows; nothing to verify"

fitness_exit
