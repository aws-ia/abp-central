# Security

## Reporting a vulnerability

If you discover a potential security issue in this project, we ask that you notify AWS/Amazon
Security through our [vulnerability reporting page](https://aws.amazon.com/security/vulnerability-reporting/).
Please do **not** create a public GitHub issue.

## What this repo is

`abp-central` holds the reusable workflows and composite actions that every module repo of the
platform calls at `@v1`. A defect here reaches every module's CI at once, so changes to it need
two people:

- `main` has no bypass and needs an approving review from a code owner other than the author;
- release tags (`v1`, `v1.4.0`) move only through `release-tag.yml`, approved by a second admin.
  Nobody can push or force-push `v*` tags.
