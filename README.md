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

jobs:
  dependency-review:
    name: dependency-review
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v6
        with:
          fetch-depth: 0

      - name: Run Limier dependency review
        uses: room215/limier-action@v2
```

Pin the action reference to the major version you trust, or to a specific commit SHA for maximum reproducibility. `limier-action@v2` requires Limier `v0.5.0` or later (`--plan-only` diff-first contract) and installs a pinned Limier release by default (`v0.5.0`), so a new Limier release does not change your verdicts until you update the action or set `limier-version`.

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
- Limier reads `fixture` and `scenario` from the pull request checkout, while repo-local `rules` are loaded from the trusted base commit (`base.sha`) in `limier ci github` (falling back to `preset:default` with `needs_review` if absent on base). Keep project config under `.limier/` and protect it with `CODEOWNERS`. Changes under `.limier/` or explicit repo-local `fixture`/`scenario`/`rules` paths always record at least `needs_review`, so review every such `needs_review` by hand, or add `needs_review` to `fail-on`.
- Limier `v0.4.1` and later reject scenarios that declare host `mounts` in `limier ci github`, and limit each review container's processes and memory.

Read Limier's [detection limits](https://github.com/room215/limier/blob/main/docs/guide/understand-results.md#detection-limits) before you trust a `good_to_go` result.

## Install Integrity

For the default pinned version, the installer verifies the archive against the checksums that ship with this action in `checksums/`. A checksum file in the action repository proves where the binary came from, not only that the download is complete. For other versions, the installer uses the release's `SHA256SUMS` manifest.

Use `limier-sha256` when you want to pin an explicit archive digest (for example, the SHA-256 of `limier_v0.5.0_linux_amd64.tar.gz`):

```yaml
- uses: room215/limier-action@v2
  with:
    limier-version: "v0.5.0"
    limier-sha256: "ed8a569838f10085b5e5da1f7c639e8f8f7f7d33ba4540c3bcd3b782888f38af"
```

`require-checksum` defaults to `"true"`, so installation fails unless the archive is verified either by `limier-sha256`, `checksums/<version>.SHA256SUMS`, or a checksum manifest attached to the Limier release. Set `require-checksum: "false"` only if you intentionally use a custom release without checksum manifests.

## Inputs

- `limier-version`: Limier release tag (`v0.5.0` or later), or `latest`. Default: `v0.5.0`.
- `limier-binary`: optional local Limier binary path, mainly for action development.
- `limier-sha256`: optional expected SHA-256 checksum for the downloaded Limier release archive. For the default version, the checksums in `checksums/` are used.
- `require-checksum`: fail installation unless the downloaded archive can be checksum-verified. Default: `true`.
- `telemetry-mode`: kernel telemetry policy, either `required` or `off`. Default: `required`.
- `fail-on`: recommendations that fail the check. Default: `block,rerun`.
- `output-dir`: output directory. Default: `out/limier`.
- `upload-artifact`: upload the output directory. Default: `true`.
- `artifact-name`: artifact name. Default: `limier-report`.
- `max-updates`: optional positive integer cap on the number of dependency upgrades evaluated in a grouped PR (defaults to Limier's built-in cap of `10`). When a PR contains more upgrades than `max-updates`, Limier evaluates the first `max-updates` upgrades and records a `needs_review` issue for the overflow (which passes under the default `fail-on: block,rerun` unless `needs_review` is included in `fail-on`).
- `ecosystem`, `package`, `current`, `candidate`: explicit single-package overrides for manual non-PR runs (rejected on pull request events so overrides cannot bypass PR diff inspection).
- `fixture`, `scenario`, `rules`: optional path or preset overrides for project-specific Limier runs.

## Outputs

- `status`: Limier CI status (`ran`, `not_applicable`, `needs_review`, or `rerun`; defaults to `rerun` if a step fails before writing outputs).
- `operator-recommendation`: Limier operator recommendation (defaults to `rerun` on step failure).
- `policy-exit-code`: exit code after applying the `fail-on` policy (defaults to `2` on step failure).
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

Use `fetch-depth: 0` on `actions/checkout` so `git merge-base` can find the common ancestor and ignore unrelated dependency commits when the base branch moves ahead. Shallow checkouts still work best-effort because `scripts/plan-limier.sh` fetches missing base and head commits on demand (against `LIMIER_CI_REPO` or the current directory), though private repositories with `persist-credentials: false` cannot fetch missing commits on demand and will fail closed with `rerun`.

Avoid trigger-level `paths` filters on required workflows. GitHub leaves required checks pending when the whole workflow is skipped by path filtering; prefer a required workflow named after the policy and let this action publish `not_applicable` when the pull request is unrelated.

## Upgrading from `v1` to `v2`

- Removed `dependabot/fetch-metadata`, `dependency-files-changed`, and `dependency-file-regex`: `limier ci github` now inspects the PR git diff directly for all PRs.
- Explicit `ecosystem`/`package`/`current`/`candidate` overrides are rejected on pull request events (use them only on manual non-PR workflows).
- Removed the need for `pull-requests: read` permission on the review workflow.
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

Kernel telemetry is required by default. On GitHub-hosted Ubuntu runners, the Action verifies Docker and cgroup v2, installs `bpftrace` when needed, and runs Limier with the privileges required for capture. It never falls back to reduced coverage automatically.

Use output-only mode only as an explicit opt-out:

```yaml
- uses: room215/limier-action@v2
  with:
    telemetry-mode: off
```

Output-only mode always requires human review (`needs_review`), even when no behavioral difference is observed.

Self-hosted runners must provide Linux, cgroup v2, Docker access, `bpftrace`, and sufficient capture privileges. Limier needs Docker daemon access and required telemetry may use non-interactive `sudo`, so treat the review as runner-level code execution and use an isolated runner.

## Artifacts

The action uploads `out/limier` as the `limier-report` artifact by default. That directory can contain:

- `build-summary.md`
- `comment.md`
- `status.json`
- `summary.md`
- `report.json` when Limier evaluated a single upgrade
- `updates/` when Limier evaluated a grouped PR with multiple upgrades
- `evidence/` when Limier ran
- `pr.txt` when the pull request number is available

If installation, planning, telemetry setup, or execution fails before Limier writes its own report, the action clears any stale files in `output-dir` and writes fresh fail-closed `rerun` outputs (including `pr.txt` when available) before publishing the summary and artifact.

Set `upload-artifact: "false"` to skip the upload, or `artifact-name` to change the artifact name.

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

The comment workflow only downloads the artifact and writes the comment; it does not execute pull request code. The comment action reads `pr.txt` and checks that it matches the triggering `workflow_run` payload before updating the comment.

## Development

Use the local binary override when testing action changes before publishing a Limier release:

```yaml
- uses: room215/limier-action@v2
  with:
    limier-binary: ./dist/limier
```

To change the default Limier version, update the `limier-version` default in `action.yml` and add the release's checksums as `checksums/<version>.SHA256SUMS`:

```sh
gh release download <version> -R room215/limier -p SHA256SUMS -O checksums/<version>.SHA256SUMS
```

Run the repository checks locally with:

```sh
for f in scripts/*.sh; do bash -n "$f"; done
tests/run.sh
```
