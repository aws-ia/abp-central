#!/usr/bin/env bats
# test_ai_clean_comment.bats — tests for abp-central/actions/ai-comment/clean-comment.sh
#
# The cleaner runs on Claude's final text before the one AI comment is posted
#. Each planted defect must be neutralised; ordinary
# review text must come through byte-for-byte.
#
# Run: bats tests/test_ai_clean_comment.bats

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../actions/ai-comment" && pwd)/clean-comment.sh"
ZWSP=$'​'

clean() { printf '%s' "$1" | bash "$SCRIPT" 2>"${BATS_TEST_TMPDIR}/stats"; }

@test "TC-CLEAN-01: a planted @mention is neutralised (zero-width space after @)" {
  run clean "Please ping @maintainer about this."
  [ "$status" -eq 0 ]
  [ "$output" = "Please ping @${ZWSP}maintainer about this." ]
}

@test "TC-CLEAN-02: team mentions and mentions at line start are neutralised" {
  run clean $'@aws-ia/platform-admins see below\n(@someone-else)'
  [ "$status" -eq 0 ]
  [ "$output" = $'@​aws-ia/platform-admins see below\n(@​someone-else)' ]
}

@test "TC-CLEAN-02b: mentions after punctuation (. / + - parentheses, backtick) are neutralised" {
  run clean 'Thanks.@maintainer (/@bob) +@carol -@dave `@erin`'
  [ "$status" -eq 0 ]
  [ "$output" = "Thanks.@${ZWSP}maintainer (/@${ZWSP}bob) +@${ZWSP}carol -@${ZWSP}dave \`@${ZWSP}erin\`" ]
  grep -q 'mentions=5' "${BATS_TEST_TMPDIR}/stats"
}

@test "TC-CLEAN-02c: mentions written as HTML entities are decoded and neutralised" {
  run clean 'a &#64;maintainer b &#x40;aws-ia/security c &#0064;x d &COMMAT;y'
  [ "$status" -eq 0 ]
  [ "$output" = "a @${ZWSP}maintainer b @${ZWSP}aws-ia/security c @${ZWSP}x d @${ZWSP}y" ]
}

@test "TC-CLEAN-03: email addresses are not changed" {
  run clean "Contact user@example.com, first.last@example.org or ops+alerts@example.org."
  [ "$status" -eq 0 ]
  [ "$output" = "Contact user@example.com, first.last@example.org or ops+alerts@example.org." ]
}

@test "TC-CLEAN-04: a planted AWS access key ID is redacted" {
  run clean "creds: AKIAABCDEFGHIJKLMNOP and ASIAQRSTUVWXYZ234567"
  [ "$status" -eq 0 ]
  [ "$output" = "creds: [redacted:aws-access-token] and [redacted:aws-access-token]" ]
}

@test "TC-CLEAN-05: an AWS secret key value after its name is redacted, the name is kept" {
  run clean 'AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY and aws_session_token: "IQoJb3JpZ2luX2VjEJr//////////wEaCXVzLWVhc3QtMSJH"'
  [ "$status" -eq 0 ]
  [ "$output" = 'AWS_SECRET_ACCESS_KEY=[redacted:aws-secret-key] and aws_session_token: "[redacted:aws-secret-key]"' ]
}

@test "TC-CLEAN-06: GitHub tokens (ghs_, ghp_, github_pat_) are redacted" {
  local pat="github_pat_$(printf 'A%.0s' $(seq 1 82))"
  run clean "a ghs_abcdefghijklmnopqrstuvwxyz0123456789AB b ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghij c ${pat}"
  [ "$status" -eq 0 ]
  [ "$output" = "a [redacted:github-app-token] b [redacted:github-pat] c [redacted:github-fine-grained-pat]" ]
}

@test "TC-CLEAN-07: a private-key block is redacted whole" {
  run clean $'before\n-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA1234\nabcd==\n-----END RSA PRIVATE KEY-----\nafter'
  [ "$status" -eq 0 ]
  [ "$output" = $'before\n[redacted:private-key]\nafter' ]
}

@test "TC-CLEAN-08: an unterminated private-key block is redacted too" {
  run clean $'-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\nAAAABG5vbmU'
  [ "$status" -eq 0 ]
  [ "$output" = "[redacted:private-key]" ]
}

@test "TC-CLEAN-09: Secrets Manager and SSM parameter ARNs are redacted; other ARNs are kept" {
  run clean 'a arn:aws:secretsmanager:us-east-1:123456789012:secret:db-pass-AbCdEf b arn:aws:ssm:eu-west-1:123456789012:parameter/app/key c arn:aws:iam::aws:policy/ReadOnlyAccess d arn:aws:s3:::my-bucket e arn:aws:iam::123456789012:role/app-role f arn:aws:lambda:us-east-1:123456789012:function:fn'
  [ "$status" -eq 0 ]
  [ "$output" = 'a [redacted:secret-arn] b [redacted:secret-arn] c arn:aws:iam::aws:policy/ReadOnlyAccess d arn:aws:s3:::my-bucket e arn:aws:iam::123456789012:role/app-role f arn:aws:lambda:us-east-1:123456789012:function:fn' ]
}

@test "TC-CLEAN-10: Slack tokens and JWTs are redacted" {
  run clean "x xoxb-1234567890-abcdefghij y eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U z"
  [ "$status" -eq 0 ]
  [ "$output" = "x [redacted:slack-token] y [redacted:jwt] z" ]
}

@test "TC-CLEAN-11: ordinary review text comes through byte-for-byte" {
  local text
  text=$(cat <<'EOF'
## Summary
The PR adds `aws_iam_role.this` and attaches `arn:aws:iam::aws:policy/ReadOnlyAccess`.

| Resource | Change |
|---|---|
| `aws_s3_bucket.logs` | `force_destroy = true` |

```hcl
resource "aws_iam_role" "this" {
  name               = "${var.name}-role"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}
```

Commit 3e4b13e0123456789abcdef0123456789abcdef0 touched `variables.tf:12`; account 123456789012 is a placeholder.
- **should-fix** `main.tf:40`: `secret_access_key = var.secret_access_key` should not have a default.
EOF
)
  run clean "$text"
  [ "$status" -eq 0 ]
  [ "$output" = "$text" ]
  grep -q 'redactions=0 mentions=0 truncated=no' "${BATS_TEST_TMPDIR}/stats"
}

@test "TC-CLEAN-12: an over-long comment is capped at MAX_CHARS, notice included" {
  local long
  long=$(head -c 70000 /dev/zero | tr '\0' 'x')
  run clean "$long"
  [ "$status" -eq 0 ]
  [ "${#output}" -le 60000 ]
  [[ "$output" == *"[truncated by ABP output cleaning]"* ]] || false
  grep -q 'truncated=yes' "${BATS_TEST_TMPDIR}/stats"
}

@test "TC-CLEAN-13: the cap counts characters, not bytes (multi-byte text is not split)" {
  local long
  long=$(for i in $(seq 1 700); do printf 'é%.0s' $(seq 1 100); done)
  run bash -c "printf '%s' \"\$1\" | MAX_CHARS=1000 bash '$SCRIPT' 2>/dev/null | iconv -f UTF-8 -t UTF-8 >/dev/null" _ "$long"
  [ "$status" -eq 0 ]
  run bash -c "printf '%s' \"\$1\" | MAX_CHARS=1000 bash '$SCRIPT' 2>/dev/null" _ "$long"
  [ "${#output}" -le 1000 ]
}

@test "TC-CLEAN-14: cleaning is idempotent" {
  local text once twice
  text="Ping @maintainer, key AKIAABCDEFGHIJKLMNOP, $(head -c 70000 /dev/zero | tr '\0' 'y')"
  once=$(printf '%s' "$text" | bash "$SCRIPT" 2>/dev/null)
  twice=$(printf '%s' "$once" | bash "$SCRIPT" 2>/dev/null)
  [ "$once" = "$twice" ]
}

@test "TC-CLEAN-15: counts are reported on stderr" {
  printf 'Hi @a and @b, AKIAABCDEFGHIJKLMNOP' | bash "$SCRIPT" >/dev/null 2>"${BATS_TEST_TMPDIR}/stats"
  grep -q '^clean: redactions=1 mentions=2 truncated=no$' "${BATS_TEST_TMPDIR}/stats"
}

@test "TC-CLEAN-16: a non-numeric MAX_CHARS is rejected" {
  run bash -c "printf x | MAX_CHARS=abc bash '$SCRIPT'"
  [ "$status" -eq 2 ]
}
