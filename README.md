# Limier Action

Run diff-first Limier dependency review in GitHub Actions for every pull request (human, Renovate, and single or grouped Dependabot PRs).

The action packages the GitHub-specific work around `limier ci github`:

- installs the selected Limier release (pinned by default with shipped checksums)
- fetches missing pull request base/head commits for shallow checkouts and runs unprivileged `limier ci github --plan-only` directly against the PR git diff
- prepares required kernel eBPF telemetry on GitHub-hosted Ubuntu runners **only** when behavioral review is needed
- runs `limier ci github` against the exact resolved commits
- publishes `out/limier/build-summary.md` to the workflow summary
- uploads `out/limier` as an artifact
- exposes a companion action for safe pull request comments

## Dependency Review

Use the action from a required `pull_request` workflow. Keep the workflow reachable for ordinary pull request updates; Limier inspects the git diff and exits `not_applicable` immediately when no dependency-relevant files changed.

```yaml
name: Dependency Review

on:
  pull_request:
    types: [opened, synchronize, reopened]

permissions:
  contents: read
  pull-requests: read

jobs:
  dependency-review:
    name: dependency-review
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v6

      - name: Run Limier dependency review
        uses: room215/limier-action@v2
```

Pin the action reference to the major version you trust, or to a specific commit SHA for maximum reproducibility. `limier-action@v2` requires Limier `v0.5.0` or later (`--plan-only` diff-first contract) and installs a pinned Limier release by default (`v0.5.0`).

`timeout-minutes` stops a package that hangs from holding the runner for hours.

## Run In Advisory Mode First

Start with a non-blocking pilot. Let the step report its result, but do not fail the job, and do not make the check required:

```yaml
      - name: Run Limier dependency review
        uses: room215/limier-action@v2
        continue-on-error: true
```

Do not use `fail-on: ""` for this. An empty value falls back to the default `block,rerun`.

## Trust Boundaries

- Use `pull_request` only. Never use `pull_request_target`: it gives the run a write token and secrets, while Limier installs and runs untrusted package code. `limier ci github` explicitly refuses fork `pull_request_target` events (`rerun`).
- Use GitHub-hosted runners. On a self-hosted runner, package code runs next to your runner, and the action can run Limier as root.
- Limier reads `fixture`, `scenario`, and `rules` from the pull request checkout, and a `suppress` rule wins over a hard block. Keep project config under `.limier/` and protect it with `CODEOWNERS`. A change under `.limier/` gives at least `needs_review`, but the run still uses the changed config, so review every such `needs_review` by hand, or add `needs_review` to `fail-on`.
- Limier `v0.4.1` and later reject scenarios that declare host `mounts` in `limier ci github`, and limit each review container's processes and memory.

Read Limier's [detection limits](https://github.com/room215/limier/blob/main/docs/guide/understand-results.md#detection-limits) before you trust a `good_to_go` result.

## Install Integrity

For the default pinned version, the installer verifies the archive against the checksums that ship with this action in `checksums/`. A checksum file in the action repository proves where the binary came from, not only that the download is complete. For other versions, the installer uses the release's `SHA256SUMS` manifest.

`require-checksum` defaults to `"true"`, so installation fails unless the archive is verified either by `limier-sha256`, `checksums/<version>.SHA256SUMS`, or a checksum manifest attached to the Limier release. Set `require-checksum: "false"` only if you intentionally use a custom release without checksum manifests.

## Inputs

- `limier-version`: Limier release tag (`v0.5.0` or later), or `latest`. Default: `v0.5.0`.
- `limier-binary`: optional local Limier binary path, mainly for action development.
- `limier-sha256`: optional expected SHA-256 checksum for the downloaded Limier release archive.
- `require-checksum`: fail installation unless the downloaded archive can be checksum-verified. Default: `true`.
- `telemetry-mode`: kernel telemetry policy, either `required` or `off`. Default: `required`.
- `fail-on`: recommendations that fail the check. Default: `block,rerun`.
- `output-dir`: output directory. Default: `out/limier`.
- `upload-artifact`: upload the output directory. Default: `true`.
- `artifact-name`: artifact name. Default: `limier-report`.
- `max-updates`: optional cap on the number of dependency upgrades evaluated in a grouped PR (defaults to Limier's built-in cap of `10`).
- `ecosystem`, `package`, `current`, `candidate`: explicit single-package overrides for manual non-PR runs (rejected on pull request events so overrides cannot bypass PR diff inspection).
- `fixture`, `scenario`, `rules`: optional path or preset overrides for project-specific Limier runs.

## Outputs

- `status`: Limier CI status (`ran`, `not_applicable`, `needs_review`, or `rerun`; defaults to `rerun` if a step crashes before writing outputs).
- `operator-recommendation`: Limier operator recommendation (defaults to `rerun` on step crash).
- `policy-exit-code`: exit code after applying the `fail-on` policy (defaults to `2` on step crash).
- `report-path`: path to `report.json` when Limier evaluated a single upgrade (empty for grouped/multi-upgrade runs; per-upgrade reports are listed in `status.json`).
- `build-summary-path`: path to `build-summary.md`.
- `summary-path`: path to `summary.md`.
- `comment-path`: path to `comment.md`.
- `status-path`: path to `status.json`.

## Diff-First Discovery

There is no separate file-regex or `dependabot/fetch-metadata` step. Limier itself inspects the pull request git diff (`pull_request.base.sha` vs `pull_request.head.sha`) during an unprivileged `--plan-only` step:

- **No dependency, lockfile, registry-config, submodule, vendored, or policy files changed:** exits `not_applicable` (`good_to_go`) immediately without installing `bpftrace` or invoking `sudo`.
- **Skip-only manual-review changes** (for example `.npmrc`, `.limier/**`, added-only dependencies, unpinned ranges without a lockfile, or unsupported ecosystems): finalizes `needs_review` directly without setting up kernel telemetry.
- **Comparable registry upgrades:** sets up kernel telemetry and runs Limier against the exact resolved `base`/`head` commits.
- **Non-PR triggers (`push`, `merge_group`, `workflow_dispatch` without overrides):** exits `not_applicable` immediately.

A shallow checkout works for standard PRs because `scripts/plan-limier.sh` fetches missing base and head commits on demand. Use `fetch-depth: 0` if you want `git merge-base` to ignore unrelated commits on a moved-ahead base branch.

Avoid trigger-level `paths` filters on required workflows. GitHub leaves required checks pending when the whole workflow is skipped by path filtering; prefer a required workflow named after the policy and let this action publish `not_applicable` when the pull request is unrelated.

## Upgrading from `v1` to `v2`

- Removed `dependabot/fetch-metadata`, `dependency-files-changed`, and `dependency-file-regex`: `limier ci github` now inspects the PR git diff directly for all PRs.
- Explicit `ecosystem`/`package`/`current`/`candidate` overrides are rejected on pull request events (use them only on manual non-PR workflows).
- Requires Limier `v0.5.0` or later.

## Project-Specific Reviews

The default Limier CI presets support generic `npm`, `pip`, and `cargo` dependency reviews. Pass `fixture`, `scenario`, and `rules` when your project needs a richer behavioral check.

```yaml
- uses: room215/limier-action@v2
  with:
    fail-on: needs_review,block,rerun
    fixture: .limier/fixtures/my-app
    scenario: .limier/scenario.yml
    rules: .limier/rules.yml
```

## PR Comments

Keep the main review workflow on `pull_request` with read-only permissions. Use the companion comment action from a privileged `workflow_run` workflow when you want Limier to post or update a pull request comment.

```yaml
name: Limier PR comment

on:
  workflow_run:
    workflows: ["Dependency Review"]
    types: [completed]

permissions:
  actions: read
  contents: read
  pull-requests: write

jobs:
  comment:
    if: >-
      ${{
        github.event.workflow_run.event == 'pull_request' &&
        github.event.workflow_run.head_repository.full_name == github.repository
      }}
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps:
      - uses: room215/limier-action/comment@v2
        with:
          run-id: ${{ github.event.workflow_run.id }}
          github-token: ${{ secrets.GITHUB_TOKEN }}
```

## Development

To update the pinned default Limier release checksums after tagging a new Limier release:

```sh
gh release download <version> -R room215/limier -p SHA256SUMS -O checksums/<version>.SHA256SUMS
```

Run the repository checks locally with:

```sh
bash -n scripts/*.sh
tests/run.sh
```
