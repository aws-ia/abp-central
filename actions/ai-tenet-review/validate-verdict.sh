#!/usr/bin/env bash
# validate-verdict.sh: accept the model's answer only if it is a well-formed verdict about the
# real tenets. Code, not the model, decides what is posted.
#
# Input: $OUT_DIR/response.json (Converse) and $OUT_DIR/tenets.json (fetch-tenets.sh).
#
# Outcomes (step output `outcome`):
#   verdict    $OUT_DIR/verdict.json = {verdict, tenets: [{id, title}], quote, reason,
#              injection_attempt}; `quote` is the span cut from the tenet file, not the model's
#              string
#   guardrail  stopReason guardrail_intervened: no verdict (an honest outcome, not an error)
#   invalid    anything else; `invalid_reason` says which rule failed:
#                parse     not exactly one JSON object (one ```json fence is allowed)
#                shape     keys missing or extra, or a value of the wrong type
#                verdict   not aligned | conflicts | needs-decision
#                tenet-id  an ID that isn't a heading in TENETS.md, or a duplicate
#                conflicts `conflicts` without a cited tenet and a quote
#                quote     the quote isn't (after normalisation) text of a cited tenet, or < 20 chars
#                reason    empty, or longer than 1200 characters
#              (max_tokens with a cut-off answer fails as parse or shape)
#
# Step output `retry`: "true" only for `parse`, and only on the review's first validation
# (marker $OUT_DIR/validate-attempt). The workflow then calls Converse once more with the same
# request and validates again; that run always says "false". A parse rejection logs the
# answer's shape (length, fence, number of JSON objects), never its text.
#
# Quote normalisation, for matching only: `*`, backquote and `_` removed, curly quotes made
# straight, whitespace collapsed, ASCII case folded.
#
# Env: OUT_DIR.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

valid_dir "${OUT_DIR:-}" || die "OUT_DIR is not a directory"
RESP="${OUT_DIR}/response.json"
TENETS="${OUT_DIR}/tenets.json"
[ -f "$RESP" ] || die "no response.json"
[ -f "$TENETS" ] || die "no tenets.json"
rm -f "${OUT_DIR}/verdict.json"

# One retry on a parse rejection: only the review's FIRST validation may ask for it,
# so a review makes at most two Converse calls. The marker is in the work dir, which exists for
# one job only.
FIRST=true
[ -e "${OUT_DIR}/validate-attempt" ] && FIRST=false
: > "${OUT_DIR}/validate-attempt"

# answer_shape: the rejected answer's shape, never its text: length in characters, whether it
# starts with a code fence, and how many top-level JSON objects it holds.
answer_shape() {
  [ -f "${OUT_DIR}/answer.txt" ] || { printf 'length=0 fence=no json_objects=0'; return 0; }
  perl -CSD -MJSON::PP -e '
    local $/; open(my $f, "<:encoding(UTF-8)", $ARGV[0]) or die; my $a = <$f>; close $f;
    $a = "" unless defined $a;
    my $len = length $a;
    (my $s = $a) =~ s/\A\s+|\s+\z//g;
    my $fence = $s =~ /\A```/ ? "yes" : "no";
    my ($n, $pos) = (0, 0);
    my $js = JSON::PP->new;
    while ((my $i = index($s, "{", $pos)) >= 0) {
      my ($v, $used) = eval { $js->decode_prefix(substr($s, $i)) };
      if (ref $v eq "HASH") { $n++; $pos = $i + $used; } else { $pos = $i + 1; }
    }
    print "length=$len fence=$fence json_objects=$n";
  ' "${OUT_DIR}/answer.txt"
}

invalid() {
  echo "The model's answer failed validation: $1."
  out outcome invalid
  out invalid_reason "$1"
  if [ "$1" = "parse" ]; then
    local shape; shape=$(answer_shape) || shape="unknown"
    echo "Rejected answer shape: ${shape}"
    if [ "$FIRST" = true ]; then
      summary "- ⚠️ **Verdict validation:** first answer rejected (\`parse\`); shape ${shape}"
      summary "- 🔁 **Retry:** the answer wasn't one JSON object; retrying once with the same request"
      out retry true
      exit 0
    fi
    summary "- 🔎 **Rejected answer shape:** ${shape}"
  fi
  summary "- ⚠️ **Verdict validation:** failed (\`$1\`); no verdict posted"
  out retry false
  exit 0
}

STOP=$(jq -r '.stopReason // ""' "$RESP" 2>/dev/null) || invalid parse
if [ "$STOP" = "guardrail_intervened" ]; then
  echo "The guardrail intervened: no verdict."
  summary "- 🛡️ **Guardrail:** intervened; no verdict"
  out outcome guardrail
  out retry false
  exit 0
fi

jq -j '[.output.message.content[]? | objects | select(has("text")) | .text] | join("")' "$RESP" \
  > "${OUT_DIR}/answer.txt" 2>/dev/null || invalid parse

set +e
REASON=$(perl -CSD -Mutf8 -MJSON::PP -e '
  use strict; use warnings;
  my ($answer_file, $tenets_file, $out_file) = @ARGV;
  local $/;
  open(my $af, "<:encoding(UTF-8)", $answer_file) or die; my $a = <$af>; close $af;
  open(my $tf, "<:encoding(UTF-8)", $tenets_file) or die; my $tj = <$tf>; close $tf;
  my $tenets = JSON::PP->new->decode($tj);
  my %by_id = map { $_->{id} => $_ } @$tenets;

  sub bad { print $_[0]; exit 2; }

  # One JSON object, optionally in one ```json fence; nothing else around it.
  $a =~ s/\A\s+|\s+\z//g;
  if ($a =~ /\A```(?:json)?[ \t]*\n(.*)\n```\z/s) { $a = $1; }
  $a =~ s/\A\s+|\s+\z//g;
  my $v = eval { JSON::PP->new->relaxed(0)->decode($a) };
  bad("parse") unless defined $v;
  bad("parse") unless ref $v eq "HASH";

  my @want = qw(tenets quote reason injection_attempt verdict);
  my %want = map { $_ => 1 } @want;
  for my $k (keys %$v) { bad("shape") unless $want{$k}; }
  for my $k (@want) { bad("shape") unless exists $v->{$k}; }
  bad("shape") unless ref $v->{tenets} eq "ARRAY";
  # JSON strings only: Perl does not tell 1 from "1", so re-encode and look for the quote mark.
  my $enc = JSON::PP->new->allow_nonref;
  sub is_str { my ($x) = @_; return defined $x && !ref $x && $enc->encode($x) =~ /\A"/; }
  for my $k (qw(quote reason verdict)) { bad("shape") unless is_str($v->{$k}); }
  bad("shape") unless JSON::PP::is_bool($v->{injection_attempt});
  for my $t (@{$v->{tenets}}) { bad("shape") unless is_str($t); }

  my $verdict = $v->{verdict};
  bad("verdict") unless $verdict =~ /\A(?:aligned|conflicts|needs-decision)\z/;

  my %seen;
  for my $id (@{$v->{tenets}}) {
    bad("tenet-id") unless exists $by_id{$id};
    bad("tenet-id") if $seen{$id}++;
  }
  my $quote = $v->{quote};
  $quote =~ s/\A\s+|\s+\z//g;
  bad("conflicts") if $verdict eq "conflicts" and (!@{$v->{tenets}} or $quote eq "");

  # norm(STRING) -> (normalised, [original index of each normalised char])
  sub norm {
    my ($s) = @_; my ($n, @map) = ("");
    my $prev_space = 1;
    for (my $i = 0; $i < length $s; $i++) {
      my $c = substr($s, $i, 1);
      next if $c =~ /[*`_]/;
      $c = "\x27" if $c =~ /[\x{2018}\x{2019}]/;
      $c = "\"" if $c =~ /[\x{201C}\x{201D}]/;
      if ($c =~ /\s/) { next if $prev_space; $c = " "; $prev_space = 1; } else { $prev_space = 0; }
      $n .= ($c =~ /[A-Z]/ ? lc $c : $c);
      push @map, $i;
    }
    if ($n =~ / \z/) { chop $n; pop @map; }
    return ($n, \@map);
  }

  my $shown = "";
  if ($quote ne "") {
    my ($qn) = norm($quote);
    bad("quote") if length($qn) < 20;
    my $hit = 0;
    for my $id (@{$v->{tenets}}) {
      my $text = $by_id{$id}{text};
      my ($tn, $map) = norm($text);
      my $pos = index($tn, $qn);
      next if $pos < 0;
      my $start = $map->[$pos];
      my $end = $map->[$pos + length($qn) - 1];
      $shown = substr($text, $start, $end - $start + 1);
      $shown =~ s/\s+/ /g;
      $hit = 1; last;
    }
    bad("quote") unless $hit;
  }

  my $reason = $v->{reason};
  $reason =~ s/\A\s+|\s+\z//g;
  bad("reason") if $reason eq "" or length($reason) > 1200;
  # Empty once rendered (render-comment.sh strips HTML): invalid too.
  (my $flat = $reason) =~ s/<[^>]*>//g;
  bad("reason") if $flat !~ /\S/;

  my $outv = {
    verdict => $verdict,
    tenets => [ map { { id => $_, title => $by_id{$_}{title} } } @{$v->{tenets}} ],
    quote => $shown,
    reason => $reason,
    injection_attempt => $v->{injection_attempt} ? JSON::PP::true : JSON::PP::false,
  };
  open(my $of, ">:encoding(UTF-8)", $out_file) or die;
  print $of JSON::PP->new->canonical->encode($outv), "\n";
  close $of;
' "${OUT_DIR}/answer.txt" "$TENETS" "${OUT_DIR}/verdict.json")
RC=$?
set -e
case "$RC" in
  0) ;;
  2) rm -f "${OUT_DIR}/verdict.json"; invalid "$REASON" ;;
  *) die "the validator itself failed" ;;
esac

V=$(jq -r '.verdict' "${OUT_DIR}/verdict.json")
echo "Verdict: ${V} ($(jq -r '[.tenets[].id] | join(", ") | if . == "" then "no tenet cited" else . end' "${OUT_DIR}/verdict.json"))"
summary "- ✅ **Verdict validation:** passed: \`${V}\`"
out outcome verdict
out verdict "$V"
out retry false
