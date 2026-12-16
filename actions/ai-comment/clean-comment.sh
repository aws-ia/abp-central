#!/usr/bin/env bash
# clean-comment.sh — deterministic output cleaning for the AI workflows' one comment.
#
# Reads Claude's final text on stdin and writes the cleaned text to stdout. Code, not the
# model, decides what gets posted. In order:
#
#   1. Redact secret-shaped strings to "[redacted:<rule>]". The rules are a documented subset
#      of gitleaks (rule IDs as in gitleaks' default config):
#        private-key            PEM private-key blocks (also an unterminated BEGIN block)
#        aws-access-token       AKIA/ASIA/ABIA/ACCA/A3Tx + 16
#        aws-secret-key         the value after a secret-key / session-token name (= or :)
#        github-pat, -oauth, -app-token, -refresh-token   ghp_/gho_/ghu_/ghs_/ghr_
#        github-fine-grained-pat   github_pat_ + 82
#        slack-token            xoxa-/xoxb-/xoxp-/xoxr-/xoxs-
#        jwt                    eyJ….eyJ….sig
#        secret-arn             Secrets Manager and SSM Parameter Store ARNs
#      Deliberately NOT redacted (over-redaction would mangle normal review text): other ARNs,
#      12-digit numbers, 40-char hex (git SHAs), generic high-entropy strings.
#   2. Neutralise @mentions: "@name" and "@org/team" become "@" + U+200B + name, so GitHub
#      neither links nor notifies. Emails (a@b.com) are untouched. Applied everywhere,
#      including code spans; the rendered text looks the same.
#   3. Cap the length at MAX_CHARS (default 60000) characters, notice included, so the posted
#      comment (plus a short header) stays under GitHub's 65536 limit.
#
# Idempotent: cleaning the output again changes nothing.
# Counts go to stderr as one line: "clean: redactions=N mentions=N truncated=yes|no".
set -euo pipefail

MAX_CHARS="${MAX_CHARS:-60000}"
case "$MAX_CHARS" in
  ''|*[!0-9]*) echo "clean-comment: MAX_CHARS must be a number" >&2; exit 2 ;;
esac

MAX_CHARS="$MAX_CHARS" exec perl -CSD -0777 -ne '
  use strict; use warnings;
  my $t = $_;
  my $red = 0;
  my $sub = sub { my ($re, $rule) = @_; my $n = ($t =~ s/$re/[redacted:$rule]/g); $red += ($n || 0); };

  # 1. Redaction (order matters: whole blocks first).
  $sub->(qr/-----BEGIN[ A-Z0-9]*PRIVATE KEY(?: BLOCK)?-----.*?-----END[ A-Z0-9]*PRIVATE KEY(?: BLOCK)?-----/s, "private-key");
  $sub->(qr/-----BEGIN[ A-Z0-9]*PRIVATE KEY(?: BLOCK)?-----[A-Za-z0-9+\/=\s]*/, "private-key");
  $sub->(qr/\b(?:A3T[A-Z0-9]|AKIA|ASIA|ABIA|ACCA)[A-Z0-9]{16}\b/, "aws-access-token");
  { my $n = ($t =~ s/((?i:(?:aws[_ -]?)?(?:secret[_ -]?access[_ -]?key|session[_ -]?token))["\x27]?\s*[:=]\s*["\x27]?)[A-Za-z0-9\/+=]{16,}/$1\[redacted:aws-secret-key]/g); $red += ($n || 0); }
  $sub->(qr/\bghp_[A-Za-z0-9]{36,255}\b/, "github-pat");
  $sub->(qr/\bgho_[A-Za-z0-9]{36,255}\b/, "github-oauth");
  $sub->(qr/\b(?:ghu|ghs)_[A-Za-z0-9]{36,255}\b/, "github-app-token");
  $sub->(qr/\bghr_[A-Za-z0-9]{36,255}\b/, "github-refresh-token");
  $sub->(qr/\bgithub_pat_[A-Za-z0-9_]{82}\b/, "github-fine-grained-pat");
  $sub->(qr/\bxox[abprs]-[A-Za-z0-9-]{10,}/, "slack-token");
  $sub->(qr/\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}={0,2}/, "jwt");
  $sub->(qr/arn:aws[a-z-]*:(?:secretsmanager|ssm):[a-z0-9-]*:\d{12}:(?:secret|parameter)[:\/][^\s`\x27"<>)\]]+/, "secret-arn");

  # 2. Mentions. GitHub links "@name" after any non-word character (start, space,
  #    punctuation such as . / + - ( ), so only an "@" right after a word character is
  #    spared: that keeps emails (a@b.com, first.last@x.org) intact. An already
  #    neutralised "@\x{200B}name" does not match again (idempotent).
  #    GitHub decodes HTML entities before it links mentions, so "&#64;", "&#x40;" and
  #    "&commat;" are turned into "@" first and then neutralised like any other.
  $t =~ s/&#0*64;|&#[xX]0*40;|&commat;/@/gi;
  my $men = ($t =~ s/(?<![A-Za-z0-9_])@(?=[A-Za-z0-9][A-Za-z0-9-]*)/\@\x{200B}/g) || 0;

  # 3. Length cap, notice included.
  my $max = $ENV{MAX_CHARS};
  my $notice = "\n\n_[truncated by ABP output cleaning]_\n";
  my $trunc = "no";
  if (length($t) > $max) { $t = substr($t, 0, $max - length($notice)) . $notice; $trunc = "yes"; }

  print $t;
  print STDERR "clean: redactions=$red mentions=$men truncated=$trunc\n";
'
