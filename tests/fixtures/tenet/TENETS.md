# Module tenets: terraform-aws-runtask-tf-plan-analyzer (DRAFT)

A draft to open as a fork PR into the module repo. The baseline below is the
template's v1 baseline, copied byte for byte between the markers; this module's own tenets
follow it. The draft fitness check for M3 is `fitness/checks/m-guardrail-on-fulfillment.sh`.

<!-- baseline:start v1 -->

## Baseline (v1)

### MB1 — The module's workflows call only the platform's central reusable workflows, at its release ref

- **Why:** module CI must run the platform's gates (repo check, scans, tests, publication), not
  its own. Before GA the release ref is the floating `@v1`; callers pass `secrets: inherit`.
- **Sources:** framework tenet F1 (module CI runs only the central workflows); `terraform-aws-template/.github/workflows/`.
- **Stability:** evolving
- **Checked by:** judgement (deferred: `mb-caller-v1`)

### MB2 — Every variable has a type and a description

- **Why:** the inputs are the module's interface; the README's input table is generated from them.
  tflint enforces this today, but a module can override tflint's config.
- **Sources:** `.config/.tflint.hcl` (`terraform_typed_variables`, `terraform_documented_variables`).
- **Stability:** evolving
- **Checked by:** judgement (deferred: `mb-variable-docs`)

### MB3 — The module never changes its own `.github/`

- **Why:** CI changes come from the template and `abp-central`, so every module runs the same
  gates. The org ruleset `prevent-workflow-edit` and CODEOWNERS lock the path.
- **Sources:** framework tenets F1 and F10 (fork-only contribution); the org module rulesets.
- **Stability:** evolving
- **Checked by:** judgement (a fleet-wide check comes later)

### MB4 — The module is usable as published

- **Why:** `examples/basic` and `tests/01_mandatory.tftest.hcl` exist, and pass `init`, `validate`
  and `test`, so every release has at least one working example.
- **Sources:** the static-test steps "Validate examples/basic directory" and "Validate mandatory
  test file" in `abp-central`.
- **Stability:** evolving
- **Checked by:** judgement (enforced today by the static tests)

### MB5 — The module's own tenets sit below the baseline, and the baseline text is never edited here

- **Why:** a later propagation replaces only the text between the markers in every module, so
  edits inside them would be lost, and edits outside them must never be.
- **Sources:** the platform's three-layer vision: framework tenets, this baseline, each module's own tenets.
- **Stability:** evolving
- **Checked by:** judgement (propagation comes later)

<!-- baseline:end -->

## This module's tenets

Drafted on 2026-11-27 from the module as it is today (`lambda.tf`, `bedrock.tf`,
`cloudfront.tf`, `kms.tf`, `secrets.tf`, `main.tf`, the README and the CHANGELOG). The maintainers
edit and own them.

### M1 — The analyzer runs as Python Lambda functions, packaged as zip archives

- **Why:** five functions (`runtask_eventbridge`, `runtask_request`, `runtask_fulfillment`,
  `runtask_callback`, `runtask_edge`) are built from `lambda/<name>/` by `make build` and shipped
  with `data.archive_file`, on one configurable runtime (`var.lambda_python_runtime`). A new
  feature fits that shape: a handler under `lambda/`, not a new runtime or a container image.
- **Sources:** `lambda.tf` (`filename`, `source_code_hash`, `runtime = local.lambda_python_runtime`), `locals.tf`, `Makefile`.
- **Stability:** evolving
- **Checked by:** judgement

### M2 — Every Run Task request is HMAC-verified before any work starts

- **Why:** the endpoint is reachable from HCP Terraform, so the EventBridge handler checks the
  `x-tfc-task-signature` header with `hmac.compare_digest` against a key in Secrets Manager
  (`runtask_hmac`, KMS-encrypted) before it forwards anything.
- **Sources:** `lambda/runtask_eventbridge/handler.py`; `secrets.tf` (`aws_secretsmanager_secret.runtask_hmac`); `lambda.tf` (`HCP_TF_HMAC_SECRET_ARN`).
- **Stability:** evolving
- **Checked by:** judgement (a static check on the handler is a candidate)

### M3 — The analysis is checked by the module's own published guardrail before it's posted

- **Why:** Terraform plans are untrusted input, and the result is posted back to HCP Terraform.
  The fulfillment Lambda gets `BEDROCK_GUARDRAIL_ID` and `BEDROCK_GUARDRAIL_VERSION` from the
  module's own `aws_bedrock_guardrail` and its published `aws_bedrock_guardrail_version`.
  `ai.py` runs every summary and analysis through `apply_guardrail` before posting it, and
  skips that step when the two variables are unset, so the wiring is what keeps it on. Today
  the model call itself (`converse_stream`) carries no guardrail. The guardrail applies to the
  output (see the note in STATUS).
- **Sources:** `lambda.tf` (`runtask_fulfillment` environment); `bedrock.tf`; `lambda/runtask_fulfillment/ai.py` (`guardrail_inspection`), `utils.py`; README "Responsible AI Integration".
- **Stability:** settled
- **Checked by:** `fitness/m-guardrail-on-fulfillment`

### M4 — A Step Functions state machine orchestrates each run

- **Why:** request, fulfillment and callback are separate functions that a state machine
  (`aws_sfn_state_machine.runtask_states`) chains, so each step stays small, retries on its own,
  and is traced (`tracing_config { mode = "Active" }`).
- **Sources:** `main.tf`; `templates/`; `lambda.tf`.
- **Stability:** evolving
- **Checked by:** judgement

### M5 — The CloudFront and WAF front door is optional

- **Why:** `deploy_waf` switches on CloudFront with a WAF web ACL and a CloudFront-only secret
  header that the handler checks (`HCP_TF_CF_SECRET_ARN`, `HCP_TF_CF_SIGNATURE`). Without it, the
  Lambda function URL is the endpoint. Both paths must keep working.
- **Sources:** `cloudfront.tf`; `variables.tf` (`deploy_waf`); `lambda.tf`; README "Secure Architecture".
- **Stability:** evolving
- **Checked by:** judgement

### M6 — Secrets and logs are encrypted with keys the module owns

- **Why:** the HMAC and CloudFront secrets and the log groups use the module's own KMS keys
  (`aws_kms_key.runtask_key`, `aws_kms_key.runtask_waf`), so access is governed by the module's
  key policies, not by an account default.
- **Sources:** `kms.tf`; `secrets.tf`; `lambda.tf`.
- **Stability:** evolving
- **Checked by:** judgement

### M7 — The module is deployed in a dedicated AWS account with Bedrock access

- **Why:** the README designs it for a dedicated account (hub-spoke), which keeps the model
  access and the Run Task endpoint apart from workload accounts.
- **Sources:** README "Architecture", "Secure Architecture".
- **Stability:** evolving
- **Checked by:** judgement
