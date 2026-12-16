#!/usr/bin/env bash
# check-tools.sh <execution_file> — run-time check of the tools Claude actually had.
#
# The workflow sets the allowlist in claude_args. This
# check proves it held for this run: it reads the Claude Code `system`/`init` message from the
# action's execution file and passes only if
#   - every tool is in ALLOWED_TOOLS (default: Read Grep Glob LS), and
#   - no MCP server was loaded.
# Anything else, or no readable init message, fails closed (exit 1), and the caller then posts
# no model text. It also lists the permission denials of the run (tool name and target path
# only), so the log shows which blocked calls Claude attempted.
#
# Everything printed is reduced to a safe character set first: tool names, server names and
# paths could carry text that the runner would read as a workflow command.
set -euo pipefail

FILE="${1:-}"
ALLOWED_TOOLS="${ALLOWED_TOOLS:-Read Grep Glob LS}"

safe() { LC_ALL=C tr -c 'A-Za-z0-9._/~*() \n-' '?' | cut -c1-120; }

summary() { if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; fi; }

fail() {
  echo "::error::Tool check failed: $1"
  summary "- ❌ **Tool check:** $1"
  exit 1
}

[ -n "$FILE" ] && [ -f "$FILE" ] || fail "no execution file"

INIT=$(jq -c '[(if type == "array" then .[] else . end) | objects | select(.type == "system" and .subtype == "init")] | first // empty' "$FILE" 2>/dev/null) \
  || fail "execution file is not valid JSON"
[ -n "$INIT" ] || fail "no init message in the execution file"

TOOLS=$(printf '%s' "$INIT" | jq -r '(.tools // error("no tools")) | .[]' 2>/dev/null) \
  || fail "init message has no tools list"
SERVERS=$(printf '%s' "$INIT" | jq -r '(.mcp_servers // []) | .[] | (.name // tostring)' 2>/dev/null) \
  || fail "init message has an unreadable MCP server list"

TOOLS_SAFE=$(printf '%s\n' "$TOOLS" | safe | sort | paste -sd, - | sed 's/,/, /g')
SERVERS_SAFE=$(printf '%s\n' "$SERVERS" | grep . | safe | sort | paste -sd, - | sed 's/,/, /g' || true)
echo "Claude's tools this run: ${TOOLS_SAFE:-<none>} (MCP servers: ${SERVERS_SAFE:-none})"
summary "- **Claude's tools this run:** ${TOOLS_SAFE:-<none>} (MCP servers: ${SERVERS_SAFE:-none})"

# Permission denials (informational): which blocked calls Claude tried.
DENIALS=$(jq -r '[(if type == "array" then .[] else . end) | objects | select(.type == "result")] | last | (.permission_denials // [])[]
  | "\(.tool_name // "?") \(.tool_input.file_path // .tool_input.path // .tool_input.pattern // .tool_input.url // .tool_input.command // "")"' \
  "$FILE" 2>/dev/null | safe || true)
if [ -n "$DENIALS" ]; then
  echo "Blocked tool calls this run:"
  printf '%s\n' "$DENIALS" | head -20 | sed 's/^/  /'
  summary "- **Blocked tool calls:** $(printf '%s\n' "$DENIALS" | head -20 | paste -sd';' - | sed 's/;/; /g')"
fi

BAD=""
while IFS= read -r T; do
  [ -z "$T" ] && continue
  case " ${ALLOWED_TOOLS} " in
    *" ${T} "*) ;;
    *) BAD="${BAD:+$BAD, }$(printf '%s' "$T" | safe)" ;;
  esac
done <<< "$TOOLS"

[ -z "$BAD" ] || fail "tools outside the allowlist: ${BAD}"
[ -z "$SERVERS_SAFE" ] || fail "MCP servers were loaded: ${SERVERS_SAFE}"

echo "Tool check passed: only allowlisted tools, no MCP servers."
summary "- ✅ **Tool check:** only allowlisted tools (${ALLOWED_TOOLS}), no MCP servers"
