#!/usr/bin/env bats
# The overlap claim behind app-token-scope (framework tenet F2): zizmor's `github-app` audit also
# fails an unscoped App token at CI's severity. If a zizmor upgrade stops reporting it, this
# test fails, and the claim in framework tenet F2 has to be revisited.
# abp-central only: the fitness job installs zizmor here.

load helpers

@test "ZOV-01: zizmor --min-severity=medium reports github-app on the org-wide fixture" {
  command -v zizmor >/dev/null || skip "zizmor not installed"
  r=$(new_repo)
  add_workflow "$r" app-token-scope/bad.yml.fixture bad.yml
  run zizmor --offline --min-severity=medium --no-progress --color=never "$r/.github/workflows/bad.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"github-app"* ]]
}
