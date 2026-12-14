# Limier Action

Run Limier in GitHub Actions with a Dependabot-friendly dependency review workflow.

The action packages the GitHub-specific work around `limier ci github`:

- installs the selected Limier release
- prepares required kernel telemetry on GitHub-hosted Ubuntu runners
- detects dependency-relevant pull request changes
- maps `dependabot/fetch-metadata` outputs into Limier's metadata contract
- publishes `out/limier/build-summary.md` to the workflow summary
- uploads `out/limier` as an artifact
- exposes a companion action for safe pull request comments

## Dependency Review

Use the action from a required `pull_request` workflow. Keep the workflow reachable for ordinary pull request updates; let the action decide whether the change is relevant.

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
        uses: room215/limier-action@v1
```

Pin the action reference to the major version you trust, or to a specific commit SHA for maximum reproducibility. The action installs a pinned Limier release by default (`v0.4.1`), so a new Limier release does not change your verdicts until you update the action or set `limier-version`. This Action targets Limier's current telemetry contract (`v0.2.0` and later) and does not support older binaries that predate `--telemetry-mode`.

`timeout-minutes` stops a package that hangs from holding the runner for hours.

## Run In Advisory Mode First

Start with a non-blocking pilot. Let the step report its result, but do not fail the job, and do not make the check required:

```yaml
      - name: Run Limier dependency review
        uses: room215/limier-action@v1
        continue-on-error: true
```

Do not use `fail-on: ""` for this. An empty value falls back to the default `block,rerun`.

## Trust Boundaries

- Use `pull_request` only. Never use `pull_request_target`: it gives the run a write token and secrets, while Limier installs and runs untrusted package code.
- Use GitHub-hosted runners. On a self-hosted runner, package code runs next to your runner, and the action can run Limier as root.
- Limier reads `fixture`, `scenario`, and `rules` from the pull request checkout, and a `suppress` rule wins over a hard block. Keep project config under `.limier/` and protect it with `CODEOWNERS`. A change under `.limier/` gives at least `needs_review`, but the run still uses the changed config, so review every such `needs_review` by hand, or add `needs_review` to `fail-on`.

- Limier `v0.4.1` and later reject scenarios that declare host `mounts` in `limier ci github`, and limit each review container's processes and memory.

Read Limier's [detection limits](https://github.com/room215/limier/blob/main/docs/guide/understand-results.md#detection-limits) before you trust a `good_to_go` result.

## Install Integrity

For the default pinned version, the installer verifies the archive against the checksums that ship with this action in `checksums/`. A checksum file in the action repository proves where the binary came from, not only that the download is complete. For other versions, the installer uses the release's `SHA256SUMS` manifest.

Use `limier-sha256` when you want to pin an explicit archive digest (for example, `limier_v0.4.1_linux_amd64.tar.gz`):

```yaml
- uses: room215/limier-action@v1
  with:
    limier-version: "v0.4.1"
    limier-sha256: "328ecdb27d3cceb56ef0ec21f64b13ba57b8513af677e2a071617c91d2d178d2"
```

`require-checksum` defaults to `"true"`, so installation fails unless the archive is verified either by `limier-sha256` or by a checksum manifest attached to the Limier release. Set `require-checksum: "false"` only if you intentionally use a custom release without checksum manifests.

## Inputs

- `limier-version`: Limier release tag, or `latest`. Default: `v0.4.1`.
- `limier-binary`: optional local Limier binary path, mainly for action development.
- `limier-sha256`: optional expected SHA-256 checksum for the downloaded Limier release archive. For the default version, the checksums in `checksums/` are used.
- `require-checksum`: fail installation unless the downloaded archive can be checksum-verified. Default: `true`.
- `telemetry-mode`: kernel telemetry policy, either `required` or `off`. Default: `required`.
- `fail-on`: recommendations that fail the check. Default: `block,rerun`.
- `output-dir`: output directory. Default: `out/limier`.
- `upload-artifact`: upload the output directory. Default: `true`.
- `artifact-name`: artifact name. Default: `limier-report`.
- `dependency-files-changed`: dependency file change signal, one of `auto`, `true`, `false`, or `unknown`. Default: `auto`.
- `dependency-file-regex`: extended regular expression used by the automatic dependency file detector.
- `ecosystem`, `package`, `current`, `candidate`: optional metadata overrides when you do not want to rely on Dependabot metadata.
- `fixture`, `scenario`, `rules`: optional path or preset overrides for project-specific Limier runs.

## Outputs

- `status`: Limier CI status, for example `ran`, `not_applicable`, `needs_review`, or `rerun`.
- `operator-recommendation`: Limier operator recommendation.
- `policy-exit-code`: exit code after applying the `fail-on` policy.
- `report-path`: path to `report.json` when Limier ran.
- `build-summary-path`: path to `build-summary.md`.
- `summary-path`: path to `summary.md`.
- `comment-path`: path to `comment.md`.
- `status-path`: path to `status.json`.

## Dependency File Detection

With the default `dependency-files-changed: auto`, the action compares the pull request against the base commit and passes the result to `limier ci github`.

The default detector uses the same file list as Limier's git-diff parser:

- npm: `package.json`, `package-lock.json`, `npm-shrinkwrap.json`, `yarn.lock`, `pnpm-lock.yaml`, `.npmrc`, `.yarnrc`, `.yarnrc.yml`
- pip: `requirements*.txt`, `*-requirements.txt`, `requirements/*.txt` (any letter case), `pyproject.toml`, `poetry.lock`, `uv.lock`, `Pipfile`, `Pipfile.lock`, `pip.conf`, `pip.ini`
- cargo: `Cargo.toml`, `Cargo.lock`, `.cargo/config`, `.cargo/config.toml`
- unsupported ecosystems (Limier reports `needs_review`; the action still sets up telemetry for these): `go.mod`, `go.sum`, `Gemfile`, `Gemfile.lock`, `composer.json`, `composer.lock`, `pom.xml`, `build.gradle`, `build.gradle.kts`, `gradle.lockfile`, `Package.swift`, `Package.resolved`, `Podfile`, `Podfile.lock`, `pubspec.yaml`, `pubspec.lock`, `mix.exs`, `mix.lock`, `bun.lock`, `bun.lockb`, `flake.lock`
- `.limier/**`
- `.github/workflows/limier*.yml`
- `.github/workflows/limier*.yaml`
- `.github/workflows/dependency-review*.yml`
- `.github/workflows/dependency-review*.yaml`

Default shallow `actions/checkout@v6` works automatically because the action fetches the pull request base commit on demand, also when you set `dependency-files-changed` yourself. You do not need `fetch-depth: 0`. If the fetch fails and Limier needs the base commit, the result is `rerun`.

When no dependency-relevant file changed and no dependency metadata was supplied, the action skips host telemetry setup, writes a `not_applicable` result, and exits successfully. When dependency-relevant files changed but no safe baseline/candidate pair is available, Limier writes `needs_review`.

Set `dependency-files-changed` explicitly when your own workflow has already classified the change:

```yaml
- uses: room215/limier-action@v1
  with:
    dependency-files-changed: ${{ steps.classifier.outputs.changed }}
```

Use `dependency-file-regex` when your repository has additional dependency manifests or local Limier configuration paths.

Avoid trigger-level `paths` filters on required workflows. GitHub leaves required checks pending when the whole workflow is skipped by path filtering, which is a poor fit for dependency review. Prefer a required workflow named after the policy, such as `dependency-review`, and let this action publish `not_applicable` when the pull request is unrelated.

## Dependabot Metadata

For Dependabot pull requests, the action runs `dependabot/fetch-metadata` and forwards its outputs to `limier ci github`:

- package ecosystem
- dependency names
- previous version
- new version
- metadata step outcome

If metadata lookup fails on a Dependabot-authored pull request, Limier reports `rerun` instead of silently passing the check. For grouped updates, Limier reads the manifest and lockfile diff and reviews each upgrade (up to 10). Changes it cannot compare safely give `needs_review`.

You can bypass Dependabot metadata with explicit inputs:

```yaml
- uses: room215/limier-action@v1
  with:
    ecosystem: npm
    package: left-pad
    current: 1.0.0
    candidate: 1.1.0
```

## Project-Specific Reviews

The default Limier CI presets support generic `npm`, `pip`, and `cargo` dependency reviews. Pass `fixture`, `scenario`, and `rules` when your project needs a richer behavioral check.

```yaml
- uses: room215/limier-action@v1
  with:
    fail-on: needs_review,block,rerun
    fixture: .limier/fixtures/my-app
    scenario: .limier/scenario.yml
    rules: .limier/rules.yml
```

Kernel telemetry is required by default. On GitHub-hosted Ubuntu runners, the Action verifies Docker and cgroup v2, installs `bpftrace` when needed, and runs Limier with the privileges required for capture. It never falls back to reduced coverage automatically.

Use output-only mode only as an explicit opt-out:

```yaml
- uses: room215/limier-action@v1
  with:
    telemetry-mode: off
```

Output-only mode always requires human review, even when no behavioral difference is observed.

Self-hosted runners must provide Linux, cgroup v2, Docker access, `bpftrace`, and sufficient capture privileges. Limier needs Docker daemon access and required telemetry may use non-interactive `sudo`, so treat the review as runner-level code execution and use an isolated runner.

## Artifacts

The action uploads `out/limier` as the `limier-report` artifact by default. That directory can contain:

- `build-summary.md`
- `comment.md`
- `status.json`
- `summary.md`
- `report.json` when Limier ran
- `evidence/` when Limier ran
- `pr.txt` when the pull request number is available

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
      - uses: room215/limier-action/comment@v1
        with:
          run-id: ${{ github.event.workflow_run.id }}
          github-token: ${{ secrets.GITHUB_TOKEN }}
```

The comment workflow only downloads the artifact and writes the comment; it does not execute pull request code. The comment action reads `pr.txt` and checks that it matches the triggering `workflow_run` payload before updating the comment.

## Development

Use the local binary override when testing action changes before publishing a Limier release:

```yaml
- uses: room215/limier-action@v1
  with:
    limier-binary: ./dist/limier
```

To change the default Limier version, update the `limier-version` default in `action.yml` and add the release's checksums as `checksums/<version>.SHA256SUMS`:

```sh
gh release download <version> -R room215/limier -p SHA256SUMS -O checksums/<version>.SHA256SUMS
```

Run the repository checks locally with:

```sh
bash -n scripts/*.sh
tests/run.sh
```
