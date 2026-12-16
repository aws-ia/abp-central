# Shared helpers for the fitness bats tests.
#
# Fixtures are stored as *.fixture (workflows: *.yml.fixture, Terraform: *.tf.fixture) so
# that actionlint, zizmor, Checkov and tflint never scan them as real files. Each test copies
# the fixtures it needs into a throwaway repo under $BATS_TEST_TMPDIR and runs a check on it.

# The repo root is the nearest ancestor holding fitness/run.sh. The tests live at
# tests/fitness/ in abp-central and at scripts/tests/fitness/ in abp-bootstrap; this file
# and the shared .bats files are identical in both.
REPO_ROOT="$BATS_TEST_DIRNAME"
while [ "$REPO_ROOT" != "/" ] && [ ! -f "$REPO_ROOT/fitness/run.sh" ]; do
  REPO_ROOT=$(dirname "$REPO_ROOT")
done
FITNESS_DIR="$REPO_ROOT/fitness"
FIXTURES="$BATS_TEST_DIRNAME/fixtures"

# line_of <file> <fixed-string>: line number of the first match.
line_of() {
  grep -nF -- "$2" "$1" | head -n 1 | cut -d: -f1
}

# new_repo: an empty throwaway repo root, printed.
new_repo() {
  local r="$BATS_TEST_TMPDIR/repo"
  rm -rf "$r"
  mkdir -p "$r/.github/workflows"
  printf '%s\n' "$r"
}

# add_workflow <repo> <fixture path under fixtures/> <workflow file name>
add_workflow() {
  cp "$FIXTURES/$2" "$1/.github/workflows/$3"
}

# add_tf <repo> <fixture path under fixtures/> <path in the repo, e.g. terraform/x/main.tf>
add_tf() {
  mkdir -p "$(dirname "$1/$3")"
  cp "$FIXTURES/$2" "$1/$3"
}

# run_check <check-id> <repo>: run one check; sets $status and $output (bats `run`).
run_check() {
  run bash "$FITNESS_DIR/checks/$1.sh" "$2"
}

# assert_finding <tenet> <check-id> <file> <line>: the output holds that annotation prefix.
assert_finding() {
  local want="::error file=$3,line=$4::[$1 $2]"
  if ! grep -qF -- "$want" <<<"$output"; then
    echo "expected a finding starting: $want"
    echo "got:"
    echo "$output"
    return 1
  fi
}
