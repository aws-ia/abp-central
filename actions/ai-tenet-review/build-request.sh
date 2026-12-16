#!/usr/bin/env bash
# build-request.sh: build the one Bedrock Converse request.
#
# $OUT_DIR/request.json has exactly these keys, and never toolConfig (tool-less by construction):
#   modelId          the workflow's model input
#   system           the fixed reviewer instructions plus TENETS.md from the default branch:
#                    trusted text, which the guardrail doesn't evaluate
#   messages         one user message, four blocks: [text: a fixed line] [text: ai-context's
#                    framing] [guardContent: ONLY the nonce-tagged sections] [text: the reminder].
#                    With guardContent present, the guardrail (PROMPT_ATTACK included) evaluates
#                    exactly the untrusted text, and none of the platform's own.
#   inferenceConfig  maxTokens 1024 only: newer models reject `temperature` (ValidationException
#                    "temperature is deprecated for this model", first live eval)
#   guardrailConfig  the module's guardrail (identifier + version), trace disabled
# jq builds the JSON from files and --arg values; nothing is spliced into JSON text.
#
# Env: OUT_DIR (holds TENETS.md), PROMPT, NONCE, REPO, MODEL, GUARDRAIL_ID, GUARDRAIL_VERSION.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"
[ -f "${OUT_DIR}/TENETS.md" ] || die "no TENETS.md in OUT_DIR"
valid_repo "${REPO:-}" || die "invalid repository"
[[ "${NONCE:-}" =~ ^[0-9a-f]{32}$ ]] || die "invalid nonce"
[ -n "${PROMPT:-}" ] || die "empty prompt"
[[ "${MODEL:-}" =~ ^[a-z0-9][a-z0-9.:-]*$ ]] || die "invalid model ID"
[[ "${GUARDRAIL_ID:-}" =~ ^([a-z0-9]+|arn:aws[a-z-]*:bedrock:[a-z0-9-]+:[0-9]{12}:guardrail/[a-z0-9]+)$ ]] || die "invalid guardrail identifier"
GUARDRAIL_VERSION="${GUARDRAIL_VERSION:-1}"
[[ "$GUARDRAIL_VERSION" =~ ^([0-9]+|DRAFT)$ ]] || die "invalid guardrail version"

SYSTEM="${OUT_DIR}/system.txt"
{
  sed "s|{{REPO}}|${REPO}|g; s|{{NONCE}}|${NONCE}|g" "${HERE}/system-prompt.md"
  printf '\n=== TENETS.md (default branch) ===\n'
  cat "${OUT_DIR}/TENETS.md"
  printf '\n=== end of TENETS.md ===\n'
} > "$SYSTEM"

PROMPT_FILE="${OUT_DIR}/prompt.txt"
printf '%s' "$PROMPT" > "$PROMPT_FILE"
rm -f "${OUT_DIR}/request.json"

# Split the prompt: ONLY the nonce-tagged sections go to guardContent. The platform's
# framing (the task line, the explanation of the markers, any size notes) and the closing
# reminder are instruction-shaped text, and PROMPT_ATTACK at HIGH blocked them in an
# ApplyGuardrail test; they go in plain text blocks, in the same order.
# Line-anchored on purpose: the framing sentence itself mentions <untrusted-NONCE ...> and
# </untrusted-NONCE> mid-line. A tag LINE can't come from untrusted text: ai-context replaces
# "untrusted-NONCE" in every item with "[removed]", and draws the nonce after reading input.
# Fails closed (no request.json) on anything but: framing, sections separated only by blank
# lines, reminder. Only blank separator lines are dropped; every other line keeps its place.
TAG="untrusted-${NONCE}"
SECTIONS=$(TAG="$TAG" OUT="$OUT_DIR" perl -CSD -e '
  use strict; use warnings;
  my $t = $ENV{TAG}; my $o = $ENV{OUT};
  local $/; my $p = <STDIN>; $p = "" unless defined $p;
  my @lines = split /\n/, $p, -1;
  my $open = qr/\A<\Q$t\E kind="[a-z-]+"[^>]*>\z/;
  my $close = "</$t>";
  my (@pre, @guard, @post, @sec);
  my ($state, $n, $dropped) = ("pre", 0, 0);
  for my $l (@lines) {
    my $is_open = $l =~ $open; my $is_close = $l eq $close;
    if ($state eq "pre") {
      if ($is_open) { $state = "in"; @sec = ($l); $n++; next; }
      die "a closing tag before any section\n" if $is_close;
      push @pre, $l;
    } elsif ($state eq "in") {
      die "a section opens inside another\n" if $is_open;
      push @sec, $l;
      if ($is_close) { push @guard, join("\n", @sec); $state = "between"; }
    } elsif ($state eq "between") {
      if ($l eq "") { $dropped++; next; }
      if ($is_open) { $state = "in"; @sec = ($l); $n++; next; }
      die "a closing tag outside a section\n" if $is_close;
      $state = "post"; push @post, $l;
    } else {
      die "a tag line after the sections\n" if $is_open or $is_close;
      push @post, $l;
    }
  }
  die "the prompt ends inside a section\n" if $state eq "in";
  die "no untrusted section\n" if $n == 0;
  # Trailing blank lines of the framing and the reminder are separators too.
  pop @pre while @pre and $pre[-1] eq "";
  pop @post while @post and $post[-1] eq "";
  my $pre = join("\n", @pre); my $post = join("\n", @post);
  die "no framing before the sections\n" unless $pre =~ /\S/;
  die "no reminder after the sections\n" unless $post =~ /\S/;
  # Same content, same order: the kept lines are the prompt minus blank lines only.
  my @kept = grep { $_ ne "" } split(/\n/, join("\n", $pre, @guard, $post), -1);
  my @want = grep { $_ ne "" } @lines;
  die "the split lost or reordered text\n" unless join("\n", @kept) eq join("\n", @want);
  for (["pre", $pre], ["guard", join("\n", @guard)], ["post", $post]) {
    open(my $f, ">:encoding(UTF-8)", "$o/prompt-$_->[0].txt") or die "write failed\n";
    print $f $_->[1]; close $f;
  }
  print $n;
' < "$PROMPT_FILE" 2> "${OUT_DIR}/split.err") || die "the prompt could not be split: $(head -c 200 "${OUT_DIR}/split.err" | LC_ALL=C tr -c 'A-Za-z0-9 ._-' ' ')"
GUARD_BYTES=$(wc -c < "${OUT_DIR}/prompt-guard.txt" | tr -d ' ')

jq -n \
  --arg model "$MODEL" \
  --rawfile system "$SYSTEM" \
  --rawfile pre "${OUT_DIR}/prompt-pre.txt" \
  --rawfile guard "${OUT_DIR}/prompt-guard.txt" \
  --rawfile post "${OUT_DIR}/prompt-post.txt" \
  --arg gid "$GUARDRAIL_ID" \
  --arg gver "$GUARDRAIL_VERSION" \
  '{
    modelId: $model,
    system: [{text: $system}],
    messages: [{
      role: "user",
      content: [
        {text: "Review the request in the guarded block below against the tenets, and answer with the JSON object only."},
        {text: $pre},
        {guardContent: {text: {text: $guard}}},
        {text: $post}
      ]
    }],
    inferenceConfig: {maxTokens: 1024},
    guardrailConfig: {guardrailIdentifier: $gid, guardrailVersion: $gver, trace: "disabled"}
  }' > "${OUT_DIR}/request.json"

echo "guardContent: ${SECTIONS} untrusted sections, ${GUARD_BYTES} bytes; framing outside the guardrail."
summary "- 🛡️ **guardContent:** ${SECTIONS} untrusted sections, ${GUARD_BYTES} bytes; framing outside the guardrail"
echo "Converse request: $(wc -c < "${OUT_DIR}/request.json" | tr -d ' ') bytes, model ${MODEL}, guardrail version ${GUARDRAIL_VERSION}, no toolConfig."
