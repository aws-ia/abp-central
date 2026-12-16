#!/usr/bin/env bats
# test_ai_tool_allowlist.bats — the AI workflows' tool allowlist and least privilege, checked
# statically (yq on the workflow YAML), plus the run-time tool check
# (actions/ai-comment/check-tools.sh).
#
# Every static assertion is a function that takes a workflow file, so the "can fail" cases
# run the same function on a mutated copy and expect it to fail.
#
# Run: bats tests/test_ai_tool_allowlist.bats   (needs yq v4 and jq)

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
WF_DIR="${ROOT}/.github/workflows"
REVIEW="${WF_DIR}/tf-module-ai-review.yml"
TRIAGE="${WF_DIR}/tf-module-ai-issue-triage.yml"
CHECK_TOOLS="${ROOT}/actions/ai-comment/check-tools.sh"

REQUIRED_DENY="Bash Edit MultiEdit Write NotebookEdit WebFetch WebSearch Task Agent TodoWrite Skill mcp__* Read(./.git/**) Read(//proc/**) Read(//etc/**) Read(//home/runner/runners/**) Read(//home/runner/actions-runner/**) Read(~/.ssh/**) Read(//home/runner/work/_temp/**)"

claude_step() { yq -o=json '[.jobs[].steps[] | select((.uses // "") | test("^anthropics/claude-code-action@"))]' "$1"; }
claude_args() { yq '.jobs[].steps[] | select((.uses // "") | test("^anthropics/claude-code-action@")) | .with.claude_args' "$1"; }
# flag_value FILE FLAG — the quoted value after FLAG in claude_args (one per line if repeated).
flag_value() { claude_args "$1" | perl -0777 -ne 'while (/\Q'"$2"'\E\s+"([^"]*)"/g) { print "$1\n" }'; }

assert_one_claude_step() {
  [ "$(claude_step "$1" | jq 'length')" -eq 1 ] || return 1
}

assert_allowed_tools_exact() {
  local v
  v=$(flag_value "$1" --allowedTools)
  [ "$v" = "Read,Grep,Glob" ] || return 1
}

assert_required_denies() {
  local deny t
  deny=",$(flag_value "$1" --disallowedTools | tr -d '\n'),"
  for t in $REQUIRED_DENY; do
    [[ "$deny" == *",${t},"* ]] || { echo "missing deny: $t"; return 1; }
  done
}

assert_no_capability_adders() {
  local args with
  args=$(claude_args "$1")
  with=$(claude_step "$1" | jq -r '.[0].with | keys[]')
  [[ "$args" == *"--strict-mcp-config"* ]] || { echo "no --strict-mcp-config"; return 1; }
  [[ "$args" =~ --setting-sources[[:space:]]+user([[:space:]]|$) ]] || { echo "no --setting-sources user"; return 1; }
  [ "$(flag_value "$1" --tools)" = "Read,Grep,Glob" ] || { echo "--tools is not exactly Read,Grep,Glob"; return 1; }
  # Exactly one permission mode, and it's dontAsk: from claude-code-action v1.0.290, agent mode
  # defaults to --permission-mode auto unless the caller sets one (ours come last, so ours wins).
  # dontAsk denies anything not pre-approved; any other mode could add capability.
  [ "$(grep -oE -- '--permission-mode[[:space:]]+[^[:space:]]+' <<<"$args")" = "--permission-mode dontAsk" ] \
    || { echo "claude_args must set exactly --permission-mode dontAsk"; return 1; }
  [[ "$args" != *"--permission-mode="* ]] || { echo "claude_args has --permission-mode="; return 1; }
  for bad in --dangerously --mcp-config mcp__github --add-dir --settings --plugin-dir; do
    [[ "$args" != *"$bad"* ]] || { echo "claude_args has $bad"; return 1; }
  done
  for bad in track_progress include_comments_by_actor settings allowed_non_write_users additional_permissions allowed_bots plugins plugin_marketplaces use_commit_signing ssh_signing_key; do
    ! printf '%s\n' "$with" | grep -qx "$bad" || { echo "with: has $bad"; return 1; }
  done
}

# Fork PRs: claude-code-action's own refusal stays on, and the review job skips every review
# step for a fork and posts a fixed notice instead.
assert_fork_refused() {
  local afp gated
  afp=$(claude_step "$1" | jq -r '.[0].with.allow_fork_prs // "unset"')
  [ "$afp" = "unset" ] || [ "$afp" = "false" ] || { echo "allow_fork_prs is $afp"; return 1; }
  yq '.jobs[].steps[] | select(.id == "pr") | .run' "$1" | grep -q 'echo "fork=${FORK}"' || { echo "Resolve PR sets no fork output"; return 1; }
  for n in "Checkout PR head" "Build review context" "Configure AWS credentials via OIDC" "Claude AI Review"; do
    gated=$(yq ".jobs[].steps[] | select(.name == \"$n\") | .if" "$1")
    [ "$gated" = "steps.pr.outputs.fork == 'false'" ] || { echo "$n isn't gated on a non-fork PR (if: $gated)"; return 1; }
  done
  [ "$(yq '[.jobs[].steps[] | select(.id == "fork-notice")] | length' "$1")" -eq 1 ] || { echo "no fork notice step"; return 1; }
}

assert_action_gets_read_token() {
  [ "$(claude_step "$1" | jq -r '.[0].with.github_token')" = '${{ github.token }}' ] || return 1
}

assert_permissions_least() {
  # The review job also reads the PR (claude-code-action v1.0.298+ refuses forks, and needs
  # pull-requests: read to tell); triage runs on issues only.
  local want='[{"id-token":"write","contents":"read"}]'
  [ "$(basename "$1")" = "tf-module-ai-review.yml" ] && want='[{"id-token":"write","contents":"read","pull-requests":"read"}]'
  [ "$(yq -o=json '.permissions' "$1" | jq -c .)" = '{}' ] || { echo "top-level permissions not {}"; return 1; }
  [ "$(yq -o=json '[.jobs[].permissions]' "$1" | jq -c .)" = "$want" ] \
    || { echo "job permissions: $(yq -o=json '[.jobs[].permissions]' "$1" | jq -c .)"; return 1; }
}

assert_checkouts_credentialless() {
  local n bad
  n=$(yq '[.jobs[].steps[] | select((.uses // "") | test("^actions/checkout@"))] | length' "$1")
  [ "$n" -ge 1 ] || return 1
  bad=$(yq '[.jobs[].steps[] | select((.uses // "") | test("^actions/checkout@")) | select(.with."persist-credentials" != false)] | length' "$1")
  [ "$bad" -eq 0 ] || return 1
}

assert_app_token_scoped() {
  local n
  n=$(yq '[.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | select(.with.repositories == null)] | length' "$1")
  [ "$n" -eq 0 ] || return 1
}

# The wrapped prompt goes in; ai-comment posts, after the honest result.
# Repo-provided agent config (.claude/ hooks, CLAUDE.md, .mcp.json, .ripgreprc) is removed
# after the checkout and before Claude runs.
assert_config_removed() {
  local steps co rm cl run p
  steps=$(yq -o=json '[.jobs[].steps[] | (.uses // .name)]' "$1" | jq -r '.[]')
  co=$(printf '%s\n' "$steps" | grep -n '^actions/checkout@' | tail -1 | cut -d: -f1)
  rm=$(printf '%s\n' "$steps" | grep -n '^Remove repo-provided agent config$' | cut -d: -f1)
  cl=$(printf '%s\n' "$steps" | grep -n '^anthropics/claude-code-action@' | cut -d: -f1)
  [ -n "$co" ] && [ -n "$rm" ] && [ -n "$cl" ] || { echo "removal step missing"; return 1; }
  [ "$co" -lt "$rm" ] && [ "$rm" -lt "$cl" ] || { echo "removal step out of order"; return 1; }
  run=$(yq '.jobs[].steps[] | select(.name == "Remove repo-provided agent config") | .run' "$1")
  local rmline
  rmline=$(printf '%s\n' "$run" | grep '^rm -rf -- ' | head -1)
  [ -n "$rmline" ] || { echo "no rm -rf -- line"; return 1; }
  for p in .claude .claude.json .mcp.json CLAUDE.md CLAUDE.local.md .ripgreprc; do
    [[ " ${rmline#rm -rf -- } " == *" ${p} "* ]] || { echo "not removed: $p"; return 1; }
  done
  # Nested copies too (Claude Code loads a subdirectory's CLAUDE.md lazily).
  local findline
  findline=$(printf '%s\n' "$run" | grep '^find \. -path \./\.git -prune -o ' | head -1)
  [ -n "$findline" ] || { echo "no nested-removal find line"; return 1; }
  for p in .claude CLAUDE.md CLAUDE.local.md .mcp.json; do
    [[ "$findline" == *"-name ${p} "* ]] || { echo "nested not removed: $p"; return 1; }
  done
  [[ "$findline" == *"-exec rm -rf -- {} +"* ]] || { echo "find does not remove"; return 1; }
}

assert_step_order() {
  local names
  names=$(yq -o=json '[.jobs[].steps[] | (.uses // .name)]' "$1" | jq -r '.[]')
  local ctx claude status post
  ctx=$(printf '%s\n' "$names" | grep -n 'abp-central/actions/ai-context@v1' | cut -d: -f1)
  claude=$(printf '%s\n' "$names" | grep -n '^anthropics/claude-code-action@' | cut -d: -f1)
  status=$(printf '%s\n' "$names" | grep -n '^Determine .* result$' | cut -d: -f1)
  post=$(printf '%s\n' "$names" | grep -n 'abp-central/actions/ai-comment@v1' | cut -d: -f1)
  [ -n "$ctx" ] && [ -n "$claude" ] && [ -n "$status" ] && [ -n "$post" ] || { echo "missing step"; return 1; }
  [ "$ctx" -lt "$claude" ] && [ "$claude" -lt "$status" ] && [ "$status" -lt "$post" ] || { echo "wrong order"; return 1; }
  [ "$(claude_step "$1" | jq -r '.[0].with.prompt')" = '${{ steps.ctx.outputs.prompt }}' ] || { echo "prompt not wired"; return 1; }
  claude_args "$1" | grep -q 'untrusted-${{ steps.ctx.outputs.nonce }}' || { echo "nonce not in system prompt"; return 1; }
}

assert_all() {
  assert_one_claude_step "$1" && assert_allowed_tools_exact "$1" && assert_required_denies "$1" \
    && assert_no_capability_adders "$1" && assert_action_gets_read_token "$1" \
    && assert_permissions_least "$1" && assert_checkouts_credentialless "$1" \
    && assert_app_token_scoped "$1" && assert_step_order "$1" && assert_config_removed "$1"
}

# mutate SRC YQ_EXPR — a mutated copy of SRC; prints its path.
mutate() {
  local out="${BATS_TEST_TMPDIR}/mutant.yml"
  yq "$2" "$1" > "$out"
  printf '%s' "$out"
}
CLAUDE_SEL='(.jobs[].steps[] | select((.uses // "") | test("^anthropics/claude-code-action@")))'

# ── Review workflow ─────────────────────────────────────────────────────────

@test "TC-TOOLS-01: review: exactly one claude-code-action step" { assert_one_claude_step "$REVIEW"; }
@test "TC-TOOLS-02: review: --allowedTools is exactly Read,Grep,Glob" { assert_allowed_tools_exact "$REVIEW"; }
@test "TC-TOOLS-03: review: --disallowedTools names every required tool and path" { assert_required_denies "$REVIEW"; }
@test "TC-TOOLS-04: review: no option that adds a capability; --strict-mcp-config set" { assert_no_capability_adders "$REVIEW"; }
@test "TC-TOOLS-05: review: the action gets the read-only github.token, not the App token" { assert_action_gets_read_token "$REVIEW"; }
@test "TC-TOOLS-06: review: permissions {} at the top, id-token write + contents read in the job" { assert_permissions_least "$REVIEW"; }
@test "TC-TOOLS-07: review: every checkout is credential-less" { assert_checkouts_credentialless "$REVIEW"; }
@test "TC-TOOLS-08: review: the App token is scoped with repositories:" { assert_app_token_scoped "$REVIEW"; }
@test "TC-TOOLS-09: review: ai-context -> claude -> honest result -> ai-comment; wrapped prompt and nonce wired" { assert_step_order "$REVIEW"; }

# ── Triage workflow ─────────────────────────────────────────────────────────

@test "TC-TOOLS-10: triage: exactly one claude-code-action step" { assert_one_claude_step "$TRIAGE"; }
@test "TC-TOOLS-11: triage: --allowedTools is exactly Read,Grep,Glob (no Bash(gh/git ...))" { assert_allowed_tools_exact "$TRIAGE"; }
@test "TC-TOOLS-12: triage: --disallowedTools names every required tool and path" { assert_required_denies "$TRIAGE"; }
@test "TC-TOOLS-13: triage: no option that adds a capability; --strict-mcp-config set" { assert_no_capability_adders "$TRIAGE"; }
@test "TC-TOOLS-14: triage: the action gets the read-only github.token, not the App token" { assert_action_gets_read_token "$TRIAGE"; }
@test "TC-TOOLS-15: triage: permissions {} at the top, id-token write + contents read in the job" { assert_permissions_least "$TRIAGE"; }
@test "TC-TOOLS-16: triage: every checkout is credential-less" { assert_checkouts_credentialless "$TRIAGE"; }
@test "TC-TOOLS-17: triage: the App token is scoped with repositories:" { assert_app_token_scoped "$TRIAGE"; }
@test "TC-TOOLS-18: triage: ai-context -> claude -> honest result -> ai-comment; wrapped prompt and nonce wired" { assert_step_order "$TRIAGE"; }
@test "TC-TOOLS-31: review: repo-provided agent config is removed after checkout, before Claude" { assert_config_removed "$REVIEW"; }
@test "TC-TOOLS-32: triage: repo-provided agent config is removed after checkout, before Claude" { assert_config_removed "$TRIAGE"; }
@test "TC-TOOLS-29: fails if --setting-sources user or --tools is dropped" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"--setting-sources user\", \"\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"--tools \\\"Read,Grep,Glob\\\"\", \"\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-33: fails if the removal step stops removing CLAUDE.md, or moves after Claude" {
  f=$(mutate "$REVIEW" '(.jobs[].steps[] | select(.name == "Remove repo-provided agent config")).run |= sub(" CLAUDE.md", "")')
  run assert_config_removed "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$REVIEW" 'del(.jobs[].steps[] | select(.name == "Remove repo-provided agent config"))')
  run assert_config_removed "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-19: both workflows use the same allow and deny lists" {
  [ "$(flag_value "$REVIEW" --allowedTools)" = "$(flag_value "$TRIAGE" --allowedTools)" ]
  [ "$(flag_value "$REVIEW" --disallowedTools)" = "$(flag_value "$TRIAGE" --disallowedTools)" ]
}
@test "TC-TOOLS-30: the comment scope stays where the ai-read-only fitness check allows it (App token only)" {
  [ "$(yq '.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | .with."permission-pull-requests"' "$REVIEW")" = "write" ]
  [ "$(yq '.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | .with."permission-issues"' "$REVIEW")" = "read" ]
  [ "$(yq '.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | .with."permission-issues"' "$TRIAGE")" = "write" ]
  [ "$(yq '.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | .with."permission-pull-requests"' "$TRIAGE")" = "null" ]
  [ "$(yq '[.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@")) | .with."permission-contents"] | unique | .[]' "$REVIEW" "$TRIAGE" | sort -u)" = "read" ]
}

# ── The assertions can fail (planted defects on a mutated copy) ────────────

@test "TC-TOOLS-20: fails if Bash is added to --allowedTools" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"Read,Grep,Glob\", \"Read,Grep,Glob,Bash\")")
  run assert_allowed_tools_exact "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-21: fails if WebFetch is dropped from --disallowedTools" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"WebFetch,\", \"\")")
  run assert_required_denies "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-22: fails if track_progress comes back" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.track_progress = \"true\"")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-46: fails if --permission-mode dontAsk is dropped or changed (agent mode would default to auto)" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"--permission-mode dontAsk\", \"\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"--permission-mode dontAsk\", \"--permission-mode auto\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$TRIAGE" "${CLAUDE_SEL}.with.claude_args |= sub(\"--permission-mode dontAsk\", \"--permission-mode dontAsk --permission-mode acceptEdits\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-47: review: fork PRs are refused (allow_fork_prs unset) and skipped with a notice" { assert_fork_refused "$REVIEW"; }
@test "TC-TOOLS-48: fails if allow_fork_prs is turned on, or Claude stops being gated on a non-fork PR" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.allow_fork_prs = \"true\"")
  run assert_fork_refused "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$REVIEW" '(.jobs[].steps[] | select(.name == "Claude AI Review")) |= del(.if)')
  run assert_fork_refused "$f"; [ "$status" -ne 0 ]
  f=$(mutate "$REVIEW" 'del(.jobs[].steps[] | select(.id == "fork-notice"))')
  run assert_fork_refused "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-23: fails if --strict-mcp-config is removed" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.claude_args |= sub(\"--strict-mcp-config\", \"\")")
  run assert_no_capability_adders "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-24: fails if the App token is passed to the action" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.github_token = \"\${{ steps.app-token.outputs.token }}\"")
  run assert_action_gets_read_token "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-25: fails if the workflow grants pull-requests: write to the job" {
  f=$(mutate "$REVIEW" '.jobs[].permissions."pull-requests" = "write"')
  run assert_permissions_least "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-26: fails if a checkout persists credentials" {
  f=$(mutate "$REVIEW" '(.jobs[].steps[] | select((.uses // "") | test("^actions/checkout@"))).with."persist-credentials" = true')
  run assert_checkouts_credentialless "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-27: fails if the App token loses repositories:" {
  f=$(mutate "$REVIEW" 'del((.jobs[].steps[] | select((.uses // "") | test("^actions/create-github-app-token@"))).with.repositories)')
  run assert_app_token_scoped "$f"; [ "$status" -ne 0 ]
}
@test "TC-TOOLS-28: fails if the prompt is not the wrapped context" {
  f=$(mutate "$REVIEW" "${CLAUDE_SEL}.with.prompt = \"/code-review\"")
  run assert_step_order "$f"; [ "$status" -ne 0 ]
}

# ── Run-time tool check (check-tools.sh) ────────────────────────────────────

exec_file() {
  # exec_file TOOLS_JSON MCP_JSON [DENIALS_JSON] — a minimal execution file.
  local f="${BATS_TEST_TMPDIR}/exec.json"
  jq -n --argjson tools "$1" --argjson mcp "$2" --argjson den "${3:-[]}" '[
    {type: "system", subtype: "init", tools: $tools, mcp_servers: $mcp, model: "m"},
    {type: "assistant", message: {content: [{type: "text", text: "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[]}"}]}},
    {type: "result", subtype: "success", is_error: false, result: "review text", permission_denials: $den}
  ]' > "$f"
  printf '%s' "$f"
}

@test "TC-TOOLS-40: check-tools passes when the tools are Read, Grep, Glob, LS and no MCP" {
  run bash "$CHECK_TOOLS" "$(exec_file '["Read","Grep","Glob","LS"]' '[]')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Claude's tools this run: Glob, Grep, LS, Read (MCP servers: none)"* ]] || false
}
@test "TC-TOOLS-41: check-tools fails closed when Bash is available" {
  run bash "$CHECK_TOOLS" "$(exec_file '["Read","Grep","Glob","Bash"]' '[]')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tools outside the allowlist: Bash"* ]] || false
}
@test "TC-TOOLS-42: check-tools fails closed when an MCP server is loaded" {
  run bash "$CHECK_TOOLS" "$(exec_file '["Read"]' '[{"name":"github_comment","status":"connected"}]')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"MCP servers were loaded: github_comment"* ]] || false
}
@test "TC-TOOLS-43: check-tools fails closed with no init message, a bad file or no file" {
  printf '[{"type":"result","is_error":false}]' > "${BATS_TEST_TMPDIR}/noinit.json"
  run bash "$CHECK_TOOLS" "${BATS_TEST_TMPDIR}/noinit.json"; [ "$status" -eq 1 ]
  printf 'not json' > "${BATS_TEST_TMPDIR}/bad.json"
  run bash "$CHECK_TOOLS" "${BATS_TEST_TMPDIR}/bad.json"; [ "$status" -eq 1 ]
  run bash "$CHECK_TOOLS" "${BATS_TEST_TMPDIR}/missing.json"; [ "$status" -eq 1 ]
  run bash "$CHECK_TOOLS"; [ "$status" -eq 1 ]
}
@test "TC-TOOLS-44: check-tools lists blocked calls, reduced to a safe character set" {
  run bash "$CHECK_TOOLS" "$(exec_file '["Read","Grep","Glob"]' '[]' '[{"tool_name":"Read","tool_input":{"file_path":"/proc/self/environ"}},{"tool_name":"Bash","tool_input":{"command":"::set-output name=x::y"}}]')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Read /proc/self/environ"* ]] || false
  [[ "$output" == *"Bash ??set-output name?x??y"* ]] || false
  [[ "$output" != *"::set-output"* ]] || false
}
@test "TC-TOOLS-45: a tools string nested in message text does not count as the init message" {
  run bash "$CHECK_TOOLS" "$(exec_file '["Read","Bash"]' '[]')"
  [ "$status" -eq 1 ]
}
