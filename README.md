# GateTest Quality Gate

Run the GateTest quality gate on every pull request. The action installs the
compiled GateTest CLI from npm, checks it, runs it on your checkout, and fails
the job when the gate blocks. Your source is scanned on the runner and is not
uploaded anywhere.

## Use it

```yaml
name: GateTest
on: [pull_request]
permissions:
  contents: read
  pull-requests: write
  checks: write
jobs:
  gate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with: { fetch-depth: 0 }
      - uses: crclabs-hq/gatetest-action@v1 # For production workflows, pin a full 40-character commit SHA (e.g. @<commit-sha> # v1)
        with:
          suite: quick
```

For production workflows, pin the action to a full 40-character commit SHA rather
than a mutable major tag (`@v1`).

Pull requests are scanned on the files they change. Pushes scan the whole
repository. Set `block: false` for a report-only run.

## What it does, in order

1. Checks that `cli-package-lock.json` pins the `@gatetest/cli` version in
   `cli-version.txt` with the sha512 integrity in `cli-integrity.txt`, then
   installs exactly that lockfile with `npm ci --ignore-scripts`, so the CLI
   and every dependency are pinned.
2. Runs `npm audit signatures`. If either step fails, the action reports
   **NOT CHECKED**, sets `gate-status` to `not-checked` and fails the job. It
   never reports a pass for a CLI it could not verify.
3. Runs the gate. The three counts come from the JSON report the CLI writes.
4. Runs the CLI's own helper subcommands: check run with line annotations,
   letter grade, one PR summary comment, and, when enabled, auto-repair,
   inline suggestions and issue tracking.

This repository holds no scanning logic. It is a launcher: argument mapping and
CI plumbing only.

## Inputs

All inputs are optional. The full list, with defaults, is in `action.yml`.
The common ones:

| Input | Default | Meaning |
|---|---|---|
| `suite` | `quick` | `quick`, `standard`, `full` or `nuclear` |
| `diff-only` | `true` | On pull requests, scan only changed files |
| `block` | `true` | Fail the job on a confident error finding |
| `report-format` | `console` | `console`, `json`, `sarif` or `junit` |
| `threshold` | empty | Minimum letter grade (A to D) |
| `working-directory` | `.` | Directory to scan |
| `cli-version` | pinned | Override the CLI version (registry signatures only) |

## Outputs

`gate-status` (`passed`, `blocked` or `not-checked`), `error-count`,
`warning-count`, `blocking-error-count`, `report-path`, `grade`, `score`.

## Not available here

The action does not upload SARIF to the Security tab, because it calls no other
action. Set `report-format: sarif` and add GitHub's `upload-sarif` step.

## Licence and support

Proprietary. See `LICENSE`. The GateTest terms are at
https://gatetest.io/legal/terms and support is at support@gatetest.io.
