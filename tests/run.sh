#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/limier-action-tests.XXXXXX")"
trap 'rm -rf "$TEST_TMP_ROOT"' EXIT

fail() {
  echo "test failed: $*" >&2
  exit 1
}

assert_eq() {
  local want="$1"
  local got="$2"
  local context="${3:-value}"

  if [ "$got" != "$want" ]; then
    fail "$context: got [$got], want [$want]"
  fi
}

assert_file_contains() {
  local path="$1"
  local expected="$2"

  if ! grep -Fq -- "$expected" "$path"; then
    fail "$path does not contain [$expected]"
  fi
}

assert_file_not_contains() {
  local path="$1"
  local unexpected="$2"

  if grep -Fq -- "$unexpected" "$path"; then
    fail "$path unexpectedly contains [$unexpected]"
  fi
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
    return
  fi
  shasum -a 256 "$1" | awk '{print $1}'
}

platform_suffix() {
  local os arch

  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) fail "unsupported test OS: $(uname -s)" ;;
  esac

  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *) fail "unsupported test architecture: $(uname -m)" ;;
  esac

  printf "%s_%s\n" "$os" "$arch"
}

action_default_version() {
  awk '
    /^  limier-version:/ { found = 1; next }
    found && /^    default: / { sub(/^    default: /, ""); print; exit }
  ' "$ROOT/action.yml"
}

run_case() {
  local name="$1"
  shift

  printf "==> %s\n" "$name"
  "$@"
}

test_plan_limier_passes_plan_only_and_inputs() {
  local tmp bin args_file expected

  tmp="$(mktemp -d "$TEST_TMP_ROOT/plan-limier.XXXXXX")"
  bin="$tmp/bin"
  args_file="$tmp/args"
  expected="$tmp/expected"
  mkdir -p "$bin"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "ci" ] && [ "${2:-}" = "github" ] && [ "${3:-}" = "--help" ]; then
  echo "  --plan-only   Inspect the diff without running Docker"
  exit 0
fi
printf "%s\n" "$@" >"${FAKE_LIMIER_ARGS:?}"
EOF
  chmod +x "$bin/limier"

  (
    cd "$tmp"
    PATH="$bin:$PATH" \
      FAKE_LIMIER_ARGS="$args_file" \
      OUTPUT_DIR=custom/out \
      FAIL_ON=needs_review,block \
      TELEMETRY_MODE=required \
      LIMIER_CI_ECOSYSTEM=npm \
      LIMIER_CI_PACKAGE=left-pad \
      LIMIER_CI_CURRENT=1.0.0 \
      LIMIER_CI_CANDIDATE=1.1.0 \
      FIXTURE=fixtures/app \
      SCENARIO=scenarios/app.yml \
      RULES=rules/default.yml \
      MAX_UPDATES=5 \
      bash "$ROOT/scripts/plan-limier.sh"
  )

  cat >"$expected" <<'EOF'
ci
github
--plan-only
--output-dir
custom/out
--fail-on
needs_review,block
--telemetry-mode
required
--ecosystem
npm
--package
left-pad
--current
1.0.0
--candidate
1.1.0
--fixture
fixtures/app
--scenario
scenarios/app.yml
--rules
rules/default.yml
--max-updates
5
EOF

  diff -u "$expected" "$args_file"
}

test_plan_limier_rejects_old_binary_without_plan_only() {
  local tmp bin err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/plan-old-bin.XXXXXX")"
  bin="$tmp/bin"
  err="$tmp/stderr"
  mkdir -p "$bin"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "Usage: limier ci github [flags]"
EOF
  chmod +x "$bin/limier"

  if (
    cd "$tmp"
    PATH="$bin:$PATH" bash "$ROOT/scripts/plan-limier.sh" >/dev/null 2>"$err"
  ); then
    fail "plan-limier unexpectedly succeeded with a binary lacking --plan-only"
  fi
  assert_file_contains "$err" "does not support --plan-only"
}

test_plan_limier_fetches_missing_pr_commits_including_moved_pr_ref() {
  local tmp bin origin seed shallow_clone full_clone args_file base_sha orig_head_sha newer_head_sha

  tmp="$(mktemp -d "$TEST_TMP_ROOT/plan-fetch.XXXXXX")"
  bin="$tmp/bin"
  origin="$tmp/origin.git"
  seed="$tmp/seed"
  shallow_clone="$tmp/shallow"
  full_clone="$tmp/full"
  args_file="$tmp/args"
  mkdir -p "$bin"

  git init --bare -q "$origin"
  git -C "$origin" config uploadpack.allowAnySHA1InWant true
  git -C "$origin" config uploadpack.allowReachableSHA1InWant true

  git clone -q "$origin" "$seed"
  git -C "$seed" config user.email limier@example.test
  git -C "$seed" config user.name "Limier Test"
  printf "v0\n" >"$seed/file.txt"
  git -C "$seed" add file.txt
  git -C "$seed" commit -q -m initial
  git -C "$seed" push -q origin HEAD:refs/heads/main

  # Create base commit on main and a PR branch with an original head commit + newer push.
  printf "v1\n" >"$seed/file.txt"
  git -C "$seed" add file.txt
  git -C "$seed" commit -q -m base
  base_sha="$(git -C "$seed" rev-parse HEAD)"
  git -C "$seed" push -q origin HEAD:refs/heads/main

  git -C "$seed" checkout -q -b pr-12
  printf "pr-v1\n" >"$seed/file.txt"
  git -C "$seed" add file.txt
  git -C "$seed" commit -q -m "pr head v1"
  orig_head_sha="$(git -C "$seed" rev-parse HEAD)"

  printf "pr-v2\n" >"$seed/file.txt"
  git -C "$seed" add file.txt
  git -C "$seed" commit -q -m "pr head v2"
  newer_head_sha="$(git -C "$seed" rev-parse HEAD)"
  git -C "$seed" push -q origin "HEAD:refs/pull/12/head"

  # Move main one commit ahead so a depth=1 clone of main lacks both base_sha and orig_head_sha.
  git -C "$seed" checkout -q main
  printf "v2\n" >"$seed/file.txt"
  git -C "$seed" add file.txt
  git -C "$seed" commit -q -m "main newer"
  git -C "$seed" push -q origin HEAD:refs/heads/main

  git clone -q --depth=1 "file://${origin}" "$shallow_clone"
  if git -C "$shallow_clone" cat-file -e "${base_sha}^{commit}" 2>/dev/null; then
    fail "shallow test clone unexpectedly already contains base_sha"
  fi
  if git -C "$shallow_clone" cat-file -e "${orig_head_sha}^{commit}" 2>/dev/null; then
    fail "shallow test clone unexpectedly already contains orig_head_sha"
  fi

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${3:-}" = "--help" ]; then
  echo "  --plan-only"
  exit 0
fi
printf "%s\n" "$@" >"${FAKE_LIMIER_ARGS:?}"
EOF
  chmod +x "$bin/limier"

  # Exercise non-pull_request event name (e.g. pull_request_review) + LIMIER_CI_REPO + moved refs/pull/12/head.
  PATH="$bin:$PATH" \
    FAKE_LIMIER_ARGS="$args_file" \
    OUTPUT_DIR="$tmp/out-shallow" \
    GITHUB_EVENT_NAME=pull_request_review \
    LIMIER_CI_REPO="$shallow_clone" \
    PULL_REQUEST_BASE_SHA="$base_sha" \
    PULL_REQUEST_HEAD_SHA="$orig_head_sha" \
    PULL_REQUEST_NUMBER=12 \
    bash "$ROOT/scripts/plan-limier.sh"

  assert_file_contains "$args_file" "--plan-only"
  git -C "$shallow_clone" cat-file -e "${base_sha}^{commit}" || fail "base_sha was not fetched into shallow clone"
  git -C "$shallow_clone" cat-file -e "${orig_head_sha}^{commit}" || fail "orig_head_sha was not fetched after moved refs/pull/12/head"
  git -C "$shallow_clone" cat-file -e "${newer_head_sha}^{commit}" || fail "refs/pull/12/head was not fetched"

  # Verify a full (non-shallow) clone is NOT turned shallow when fetching a missing PR commit.
  git clone -q "file://${origin}" "$full_clone"
  assert_eq "false" "$(git -C "$full_clone" rev-parse --is-shallow-repository)" "pre-fetch full clone shallow state"

  PATH="$bin:$PATH" \
    FAKE_LIMIER_ARGS="$args_file" \
    OUTPUT_DIR="$tmp/out-full" \
    GITHUB_EVENT_NAME=pull_request \
    LIMIER_CI_REPO="$full_clone" \
    PULL_REQUEST_BASE_SHA="$base_sha" \
    PULL_REQUEST_HEAD_SHA="$orig_head_sha" \
    PULL_REQUEST_NUMBER=12 \
    bash "$ROOT/scripts/plan-limier.sh"

  git -C "$full_clone" cat-file -e "${orig_head_sha}^{commit}" || fail "orig_head_sha was not fetched into full clone"
  assert_eq "false" "$(git -C "$full_clone" rev-parse --is-shallow-repository)" "post-fetch full clone shallow state"
}

test_plan_limier_rejects_ambient_ref_overrides_on_pr_event() {
  local tmp bin err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/plan-ambient-refs.XXXXXX")"
  bin="$tmp/bin"
  err="$tmp/stderr"
  mkdir -p "$bin"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "  --plan-only"
EOF
  chmod +x "$bin/limier"

  if PATH="$bin:$PATH" \
    OUTPUT_DIR="$tmp/out" \
    PULL_REQUEST_BASE_SHA=0123456789abcdef0123456789abcdef01234567 \
    PULL_REQUEST_HEAD_SHA=fedcba9876543210fedcba9876543210fedcba98 \
    LIMIER_CI_BASE_REF=main \
    LIMIER_CI_HEAD_REF=HEAD \
    bash "$ROOT/scripts/plan-limier.sh" >/dev/null 2>"$err"; then
    fail "plan-limier accepted ambient ref overrides on a PR event without LIMIER_CI_REPO"
  fi
  assert_file_contains "$err" "cannot override pull request event SHAs"

  if PATH="$bin:$PATH" \
    OUTPUT_DIR="$tmp/out" \
    PULL_REQUEST_BASE_SHA=0123456789abcdef0123456789abcdef01234567 \
    PULL_REQUEST_HEAD_SHA=fedcba9876543210fedcba9876543210fedcba98 \
    LIMIER_CI_REPO="$tmp" \
    LIMIER_CI_BASE_REF=main \
    bash "$ROOT/scripts/plan-limier.sh" >/dev/null 2>"$err"; then
    fail "plan-limier accepted partial LIMIER_CI_BASE_REF override on a PR event"
  fi
  assert_file_contains "$err" "must both be set"
}

test_scripts_reject_invalid_max_updates() {
  local tmp bin err bad

  tmp="$(mktemp -d "$TEST_TMP_ROOT/max-updates.XXXXXX")"
  bin="$tmp/bin"
  err="$tmp/stderr"
  mkdir -p "$bin"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "  --plan-only"
EOF
  chmod +x "$bin/limier"

  for bad in 0 -1 abc 1.5 " 2" $'1\nfoo'; do
    if PATH="$bin:$PATH" OUTPUT_DIR="$tmp/out" MAX_UPDATES="$bad" \
      bash "$ROOT/scripts/plan-limier.sh" >/dev/null 2>"$err"; then
      fail "plan-limier accepted invalid max-updates=[$bad]"
    fi
    assert_file_contains "$err" "Unsupported max-updates value"

    if PATH="$bin:$PATH" OUTPUT_DIR="$tmp/out" MAX_UPDATES="$bad" \
      bash "$ROOT/scripts/run-limier.sh" >/dev/null 2>"$err"; then
      fail "run-limier accepted invalid max-updates=[$bad]"
    fi
    assert_file_contains "$err" "Unsupported max-updates value"
  done
}

test_scripts_reject_unsafe_output_dir() {
  local tmp bin target err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/unsafe-out.XXXXXX")"
  bin="$tmp/bin"
  target="$tmp/target"
  err="$tmp/stderr"
  mkdir -p "$bin" "$target" "$tmp/nested-out"
  printf "do not touch\n" >"$target/comment.md"
  ln -s "$target" "$tmp/symlink-out"
  ln -s "$target" "$tmp/nested-out/evidence"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "  --plan-only"
EOF
  chmod +x "$bin/limier"

  for bad_dir in "$tmp/symlink-out" "$tmp/symlink-out/sub" "$tmp/nested-out" "a/../b" "." "/" "-out" "--reference=foo" $'out\ninjected'; do
    if PATH="$bin:$PATH" OUTPUT_DIR="$bad_dir" \
      bash "$ROOT/scripts/plan-limier.sh" >/dev/null 2>"$err"; then
      fail "plan-limier accepted unsafe OUTPUT_DIR=[$bad_dir]"
    fi
    assert_file_contains "$err" "Refusing"
    if PATH="$bin:$PATH" OUTPUT_DIR="$bad_dir" \
      bash "$ROOT/scripts/run-limier.sh" >/dev/null 2>"$err"; then
      fail "run-limier accepted unsafe OUTPUT_DIR=[$bad_dir]"
    fi
    assert_file_contains "$err" "Refusing"
    if OUTPUT_DIR="$bad_dir" \
      bash "$ROOT/scripts/write-fallback-rerun.sh" >/dev/null 2>"$err"; then
      fail "write-fallback-rerun accepted unsafe OUTPUT_DIR=[$bad_dir]"
    fi
    assert_file_contains "$err" "Refusing"
  done

  assert_file_contains "$target/comment.md" "do not touch"
}

test_write_fallback_rerun_wipes_stale_outputs_and_writes_pr_number() {
  local tmp out gh_out

  tmp="$(mktemp -d "$TEST_TMP_ROOT/fallback.XXXXXX")"
  out="$tmp/out"
  gh_out="$tmp/github_output"
  mkdir -p "$out/evidence" "$out/updates/01-npm-left-pad"

  printf "good_to_go stale\n" >"$out/comment.md"
  printf "good_to_go stale\n" >"$out/build-summary.md"
  printf '{"operator_recommendation":"good_to_go"}\n' >"$out/report.json"
  printf "stale\n" >"$out/evidence/run.log"
  printf "{}\n" >"$out/updates/01-npm-left-pad/report.json"

  OUTPUT_DIR="$out" \
    PULL_REQUEST_NUMBER=42 \
    GITHUB_OUTPUT="$gh_out" \
    bash "$ROOT/scripts/write-fallback-rerun.sh"

  [ ! -e "$out/report.json" ] || fail "fallback left stale report.json behind"
  [ ! -e "$out/evidence" ] || fail "fallback left stale evidence/ behind"
  [ ! -e "$out/updates" ] || fail "fallback left stale updates/ behind"

  assert_file_contains "$out/comment.md" 'Status: `rerun`'
  assert_file_not_contains "$out/comment.md" "good_to_go"
  assert_file_contains "$out/build-summary.md" 'Operator recommendation: `rerun`'
  assert_eq "42" "$(cat "$out/pr.txt")" "fallback pr.txt"
  assert_file_contains "$out/status.json" '"status": "rerun"'
  assert_file_contains "$out/status.json" '"pr_number": 42'
  assert_file_contains "$out/status.json" '"policy_exit_code": 2'
  if command -v jq >/dev/null 2>&1; then
    jq -e '.status == "rerun" and .operator_recommendation == "rerun" and .policy_exit_code == 2 and .pr_number == 42' "$out/status.json" >/dev/null
  fi
  assert_file_contains "$gh_out" "wrote=true"
  assert_file_contains "$gh_out" "comment-path=${out}/comment.md"
  assert_file_contains "$gh_out" "status-path=${out}/status.json"
}

test_run_limier_maps_inputs_and_resolved_shas_to_cli_args() {
  local tmp bin args_file expected

  tmp="$(mktemp -d "$TEST_TMP_ROOT/run-limier.XXXXXX")"
  bin="$tmp/bin"
  args_file="$tmp/args"
  expected="$tmp/expected"
  mkdir -p "$bin"

  cat >"$bin/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf "%s\n" "$@" >"${FAKE_LIMIER_ARGS:?}"
EOF
  chmod +x "$bin/limier"

  (
    cd "$tmp"
    PATH="$bin:$PATH" \
      FAKE_LIMIER_ARGS="$args_file" \
      OUTPUT_DIR=custom/out \
      FAIL_ON=needs_review,block \
      RESOLVED_BASE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
      RESOLVED_HEAD_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb \
      FIXTURE=fixtures/app \
      SCENARIO=scenarios/app.yml \
      RULES=rules/default.yml \
      MAX_UPDATES=12 \
      bash "$ROOT/scripts/run-limier.sh"
  )

  cat >"$expected" <<'EOF'
ci
github
--output-dir
custom/out
--fail-on
needs_review,block
--telemetry-mode
required
--base-ref
aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
--head-ref
bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
--fixture
fixtures/app
--scenario
scenarios/app.yml
--rules
rules/default.yml
--max-updates
12
EOF

  diff -u "$expected" "$args_file"
}

test_run_limier_preserves_required_ci_environment_under_sudo() {
  local tmp bin args_file output_value event_name_value event_path_value base_ref_value head_ref_value repo_value log_value docker_value token_value chown_log

  tmp="$(mktemp -d "$TEST_TMP_ROOT/run-limier-root.XXXXXX")"
  bin="$tmp/bin"
  args_file="$tmp/args"
  output_value="$tmp/github_output_value"
  event_name_value="$tmp/event_name_value"
  event_path_value="$tmp/event_path_value"
  base_ref_value="$tmp/base_ref_value"
  head_ref_value="$tmp/head_ref_value"
  repo_value="$tmp/repo_value"
  log_value="$tmp/log_level_value"
  docker_value="$tmp/docker_host_value"
  token_value="$tmp/github_token_value"
  chown_log="$tmp/chown_log"
  mkdir -p "$bin"

  cat >"$bin/limier" <<EOF
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$tmp/out"
printf "%s\n" "\$@" >"$args_file"
printf "%s\n" "\${GITHUB_OUTPUT:-}" >"$output_value"
printf "%s\n" "\${GITHUB_EVENT_NAME:-}" >"$event_name_value"
printf "%s\n" "\${GITHUB_EVENT_PATH:-}" >"$event_path_value"
printf "%s\n" "\${LIMIER_CI_BASE_REF:-}" >"$base_ref_value"
printf "%s\n" "\${LIMIER_CI_HEAD_REF:-}" >"$head_ref_value"
printf "%s\n" "\${LIMIER_CI_REPO:-}" >"$repo_value"
printf "%s\n" "\${LIMIER_LOG_LEVEL:-}" >"$log_value"
printf "%s\n" "\${DOCKER_HOST:-}" >"$docker_value"
printf "%s\n" "\${GITHUB_TOKEN:-}" >"$token_value"
EOF
  chmod +x "$bin/limier"

  cat >"$bin/chown" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf "%s\n" "\$*" >"$chown_log"
EOF
  chmod +x "$bin/chown"

  cat >"$bin/sudo" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" != -n ]; then
  exit 64
fi
shift
exec env -i PATH="$PATH" "$@"
EOF
  chmod +x "$bin/sudo"

  PATH="$bin:$PATH" \
    OUTPUT_DIR="$tmp/out" \
    TELEMETRY_MODE=required \
    TELEMETRY_RUN_AS_ROOT=true \
    GITHUB_EVENT_NAME=pull_request \
    GITHUB_EVENT_PATH="$tmp/event.json" \
    GITHUB_OUTPUT="$tmp/github_output" \
    GITHUB_TOKEN="ghs_must_not_be_forwarded" \
    LIMIER_CI_BASE_REF=abc123 \
    LIMIER_CI_HEAD_REF=def456 \
    LIMIER_CI_REPO="$tmp/repo" \
    LIMIER_LOG_LEVEL=debug \
    DOCKER_HOST=unix:///custom/docker.sock \
    bash "$ROOT/scripts/run-limier.sh"

  assert_file_contains "$args_file" "--telemetry-mode"
  assert_file_contains "$args_file" "required"
  assert_eq "$tmp/github_output" "$(cat "$output_value")" "root GITHUB_OUTPUT"
  assert_eq "pull_request" "$(cat "$event_name_value")" "root GITHUB_EVENT_NAME"
  assert_eq "$tmp/event.json" "$(cat "$event_path_value")" "root GITHUB_EVENT_PATH"
  assert_eq "abc123" "$(cat "$base_ref_value")" "root LIMIER_CI_BASE_REF"
  assert_eq "def456" "$(cat "$head_ref_value")" "root LIMIER_CI_HEAD_REF"
  assert_eq "$tmp/repo" "$(cat "$repo_value")" "root LIMIER_CI_REPO"
  assert_eq "debug" "$(cat "$log_value")" "root LIMIER_LOG_LEVEL"
  assert_eq "unix:///custom/docker.sock" "$(cat "$docker_value")" "root DOCKER_HOST"
  assert_eq "" "$(cat "$token_value")" "root GITHUB_TOKEN must not be forwarded"
  assert_file_contains "$chown_log" "-hR"
  assert_file_contains "$chown_log" "$tmp/out"
}

test_setup_telemetry_off_skips_host_setup() {
  local tmp out

  tmp="$(mktemp -d "$TEST_TMP_ROOT/telemetry-off.XXXXXX")"
  out="$tmp/github_output"

  GITHUB_OUTPUT="$out" \
    TELEMETRY_MODE=off \
    bash "$ROOT/scripts/setup-telemetry.sh"

  assert_eq "run-as-root=false" "$(cat "$out")" "off telemetry setup"
}

test_setup_telemetry_rejects_unknown_mode() {
  local tmp out err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/telemetry-invalid.XXXXXX")"
  out="$tmp/github_output"
  err="$tmp/stderr"

  if GITHUB_OUTPUT="$out" TELEMETRY_MODE=optional bash "$ROOT/scripts/setup-telemetry.sh" 2>"$err"; then
    fail "invalid telemetry mode unexpectedly succeeded"
  fi

  assert_file_contains "$err" "Unsupported telemetry mode: optional"
}

test_install_limier_uses_local_binary_override() {
  local tmp source_bin installed path_file

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-local.XXXXXX")"
  source_bin="$tmp/limier-source"
  path_file="$tmp/github_path"

  cat >"$source_bin" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = version ]; then
  echo "limier test-local"
  exit 0
fi
exit 64
EOF
  chmod +x "$source_bin"

  RUNNER_TEMP="$tmp/runner" \
    GITHUB_PATH="$path_file" \
    LIMIER_BINARY="$source_bin" \
    bash "$ROOT/scripts/install-limier.sh" >"$tmp/stdout"

  installed="$tmp/runner/limier-action/bin/limier"
  [ -x "$installed" ] || fail "installed local limier is not executable"
  assert_file_contains "$tmp/stdout" "limier test-local"
  assert_eq "$tmp/runner/limier-action/bin" "$(cat "$path_file")" "GITHUB_PATH"
}

test_install_limier_verifies_release_checksum_manifest() {
  local tmp platform version archive archive_path build_dir bin checksum manifest installed

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-remote.XXXXXX")"
  platform="$(platform_suffix)"
  version=v1.2.3
  archive="limier_${version}_${platform}.tar.gz"
  archive_path="$tmp/$archive"
  build_dir="$tmp/build"
  bin="$tmp/bin"
  manifest="$tmp/checksums.txt"
  mkdir -p "$build_dir" "$bin"

  cat >"$build_dir/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = version ]; then
  echo "limier test-remote"
  exit 0
fi
exit 64
EOF
  chmod +x "$build_dir/limier"
  tar -C "$build_dir" -czf "$archive_path" limier
  checksum="$(sha256_file "$archive_path")"
  printf "%s  %s\n" "$checksum" "$archive" >"$manifest"

  cat >"$bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

out=""
url=""
write_out=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) write_out="$2"; shift 2 ;;
    -H | --retry | --retry-delay) shift 2 ;;
    --retry=* | --retry-delay=*) echo "option $1: is unknown" >&2; exit 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done

if [ -n "${CURL_LOG:-}" ]; then
  printf "%s\n" "$url" >>"$CURL_LOG"
fi

write_payload() {
  if [ -n "$out" ]; then
    cp "$1" "$out"
  else
    cat "$1"
  fi
}

case "$url" in
  https://github.com/room215/limier/releases/latest)
    if [ "$write_out" = "%{url_effective}" ]; then
      printf "https://github.com/room215/limier/releases/tag/v1.2.3"
      exit 0
    fi
    exit 22
    ;;
  https://github.com/room215/limier/releases/download/v1.2.3/SHA256SUMS)
    write_payload "${FAKE_CHECKSUMS:?}"
    ;;
  https://github.com/room215/limier/releases/download/v1.2.3/*.tar.gz)
    write_payload "${FAKE_ARCHIVE:?}"
    ;;
  *)
    exit 22
    ;;
esac
EOF
  chmod +x "$bin/curl"

  PATH="$bin:$PATH" \
    RUNNER_TEMP="$tmp/runner" \
    LIMIER_VERSION=latest \
    LIMIER_REQUIRE_CHECKSUM=true \
    FAKE_ARCHIVE="$archive_path" \
    FAKE_CHECKSUMS="$manifest" \
    CURL_LOG="$tmp/curl.log" \
    bash "$ROOT/scripts/install-limier.sh" >"$tmp/stdout"

  installed="$tmp/runner/limier-action/bin/limier"
  [ -x "$installed" ] || fail "installed remote limier is not executable"
  assert_file_contains "$tmp/stdout" "limier test-remote"
  assert_file_contains "$tmp/curl.log" "https://github.com/room215/limier/releases/download/v1.2.3/SHA256SUMS"
  if grep -Fq "api.github.com" "$tmp/curl.log"; then
    fail "latest resolution unexpectedly fell back to rate-limited api.github.com"
  fi
  if grep -Fq "checksums.txt" "$tmp/curl.log"; then
    fail "checksum download should try SHA256SUMS first without 404 probes"
  fi
}

test_install_limier_requires_checksum_by_default() {
  local tmp platform version archive archive_path build_dir bin err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-no-checksum.XXXXXX")"
  platform="$(platform_suffix)"
  version=v1.2.3
  archive="limier_${version}_${platform}.tar.gz"
  archive_path="$tmp/$archive"
  build_dir="$tmp/build"
  bin="$tmp/bin"
  err="$tmp/stderr"
  mkdir -p "$build_dir" "$bin"

  cat >"$build_dir/limier" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$build_dir/limier"
  tar -C "$build_dir" -czf "$archive_path" limier

  cat >"$bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H | -w | --retry | --retry-delay) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  https://github.com/room215/limier/releases/download/v1.2.3/*.tar.gz) cp "${FAKE_ARCHIVE:?}" "$out" ;;
  *) exit 22 ;;
esac
EOF
  chmod +x "$bin/curl"

  if PATH="$bin:$PATH" \
    RUNNER_TEMP="$tmp/runner" \
    LIMIER_VERSION=v1.2.3 \
    FAKE_ARCHIVE="$archive_path" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install unexpectedly succeeded without checksum manifest when require-checksum defaulted to true"
  fi

  assert_file_contains "$err" "Unable to verify Limier archive"
}

test_install_limier_prefers_pinned_checksums() {
  local tmp platform version archive archive_path build_dir bin manifest err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-pinned.XXXXXX")"
  platform="$(platform_suffix)"
  version="$(action_default_version)"
  [ -n "$version" ] || fail "failed to read limier-version default from action.yml"
  [ -f "$ROOT/checksums/${version}.SHA256SUMS" ] || fail "no pinned checksums for default version $version"
  archive="limier_${version}_${platform}.tar.gz"
  archive_path="$tmp/$archive"
  build_dir="$tmp/build"
  bin="$tmp/bin"
  manifest="$tmp/SHA256SUMS"
  err="$tmp/stderr"
  mkdir -p "$build_dir" "$bin"

  printf '#!/usr/bin/env bash\nexit 0\n' >"$build_dir/limier"
  chmod +x "$build_dir/limier"
  tar -C "$build_dir" -czf "$archive_path" limier
  printf "%s  %s\n" "$(sha256_file "$archive_path")" "$archive" >"$manifest"

  cat >"$bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H | -w | --retry | --retry-delay) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  */SHA256SUMS) cp "${FAKE_CHECKSUMS:?}" "$out" ;;
  *.tar.gz) cp "${FAKE_ARCHIVE:?}" "$out" ;;
  *) exit 22 ;;
esac
EOF
  chmod +x "$bin/curl"

  if PATH="$bin:$PATH" \
    RUNNER_TEMP="$tmp/runner" \
    LIMIER_VERSION="$version" \
    FAKE_ARCHIVE="$archive_path" \
    FAKE_CHECKSUMS="$manifest" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted an archive that does not match the pinned checksums"
  fi

  assert_file_contains "$err" "Limier archive checksum mismatch"
}

test_install_limier_rejects_non_tag_versions() {
  local tmp err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-bad-version.XXXXXX")"
  err="$tmp/stderr"

  if RUNNER_TEMP="$tmp/runner" LIMIER_VERSION="../checksums/v0.6.0" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted a version with a path in it"
  fi
  assert_file_contains "$err" "Unsupported Limier version"

  if RUNNER_TEMP="$tmp/runner" LIMIER_VERSION=$'v0.6.0\n/../../evil' \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted a multi-line version"
  fi
  assert_file_contains "$err" "Unsupported Limier version"

  if RUNNER_TEMP="$tmp/runner" LIMIER_VERSION="" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted an empty version"
  fi
  assert_file_contains "$err" "limier-version is empty"
}

test_write_fallback_rerun_rejects_multiline_pr_number_injection() {
  local tmp out gh_out

  tmp="$(mktemp -d "$TEST_TMP_ROOT/fallback-multiline.XXXXXX")"
  out="$tmp/out"
  gh_out="$tmp/github_output"

  OUTPUT_DIR="$out" \
    PULL_REQUEST_NUMBER=$'42\n,"injected":true' \
    GITHUB_OUTPUT="$gh_out" \
    bash "$ROOT/scripts/write-fallback-rerun.sh"

  [ ! -e "$out/pr.txt" ] || fail "fallback wrote pr.txt for multi-line PULL_REQUEST_NUMBER"
  assert_file_not_contains "$out/status.json" "injected"
  assert_file_not_contains "$out/status.json" "pr_number"
  if command -v jq >/dev/null 2>&1; then
    jq -e '.status == "rerun" and .policy_exit_code == 2 and (has("pr_number") | not)' "$out/status.json" >/dev/null
  fi
}

test_install_limier_api_fallback_handles_large_payload_without_sigpipe() {
  local tmp platform version archive archive_path build_dir bin checksum manifest

  tmp="$(mktemp -d "$TEST_TMP_ROOT/install-api-fallback.XXXXXX")"
  platform="$(platform_suffix)"
  version=v1.2.4
  archive="limier_${version}_${platform}.tar.gz"
  archive_path="$tmp/$archive"
  build_dir="$tmp/build"
  bin="$tmp/bin"
  manifest="$tmp/SHA256SUMS"
  mkdir -p "$build_dir" "$bin"

  cat >"$build_dir/limier" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = version ]; then
  echo "limier test-api-fallback"
  exit 0
fi
exit 64
EOF
  chmod +x "$build_dir/limier"
  tar -C "$build_dir" -czf "$archive_path" limier
  checksum="$(sha256_file "$archive_path")"
  printf "%s  ./%s\n" "$checksum" "$archive" >"$manifest"

  cat >"$bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H | -w | --retry | --retry-delay) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  https://github.com/room215/limier/releases/latest)
    # Force API fallback.
    exit 22
    ;;
  https://api.github.com/repos/room215/limier/releases/latest)
    # Emit a large (>256KB) multi-line JSON response with two tag_name fields so
    # `curl | sed | head -n 1` closes the pipe early and fails with SIGPIPE under pipefail.
    printf '{\n  "tag_name": "v1.2.4",\n  "name": "v1.2.4",\n  "body": "first",\n'
    printf '  "nested": {"tag_name": "v9.9.9"},\n  "padding": "'
    head -c 300000 /dev/zero | tr '\0' 'a'
    printf '"\n}\n'
    ;;
  https://github.com/room215/limier/releases/download/v1.2.4/SHA256SUMS)
    cp "${FAKE_CHECKSUMS:?}" "$out"
    ;;
  https://github.com/room215/limier/releases/download/v1.2.4/*.tar.gz)
    cp "${FAKE_ARCHIVE:?}" "$out"
    ;;
  *)
    exit 22
    ;;
esac
EOF
  chmod +x "$bin/curl"

  PATH="$bin:$PATH" \
    RUNNER_TEMP="$tmp/runner" \
    LIMIER_VERSION=latest \
    LIMIER_REQUIRE_CHECKSUM=true \
    FAKE_ARCHIVE="$archive_path" \
    FAKE_CHECKSUMS="$manifest" \
    bash "$ROOT/scripts/install-limier.sh" >"$tmp/stdout"

  assert_file_contains "$tmp/stdout" "limier test-api-fallback"
}

test_setup_telemetry_required_forwards_docker_env_and_handles_root() {
  if [ "$(uname -s)" != Linux ] || [ ! -f /sys/fs/cgroup/cgroup.controllers ]; then
    return 0
  fi

  local tmp bin out docker_host_log docker_config_log apt_log
  tmp="$(mktemp -d "$TEST_TMP_ROOT/telemetry-req.XXXXXX")"
  bin="$tmp/bin"
  out="$tmp/github_output"
  docker_host_log="$tmp/docker_host"
  docker_config_log="$tmp/docker_config"
  apt_log="$tmp/apt_log"
  mkdir -p "$bin"

  cat >"$bin/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" = info ]; then
  printf "%s\n" "\${DOCKER_HOST:-}" >"$docker_host_log"
  printf "%s\n" "\${DOCKER_CONFIG:-}" >"$docker_config_log"
  exit 0
fi
exit 64
EOF
  chmod +x "$bin/docker"

  cat >"$bin/bpftrace" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = "--info" ] && exit 0
exit 64
EOF
  chmod +x "$bin/bpftrace"

  cat >"$bin/sudo" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = -n ] || exit 64
shift
if [ "${1:-}" = true ]; then
  exit 0
fi
exec env -i PATH="$PATH" "$@"
EOF
  chmod +x "$bin/sudo"

  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    # Non-root with sudo forwards DOCKER_HOST and DOCKER_CONFIG.
    PATH="$bin:$PATH" \
      GITHUB_OUTPUT="$out" \
      TELEMETRY_MODE=required \
      DOCKER_HOST="unix:///custom/docker.sock" \
      DOCKER_CONFIG="/tmp/custom-docker-cfg" \
      bash "$ROOT/scripts/setup-telemetry.sh"

    assert_eq "run-as-root=true" "$(cat "$out")" "required telemetry sudo run-as-root"
    assert_eq "unix:///custom/docker.sock" "$(cat "$docker_host_log")" "setup-telemetry forwarded DOCKER_HOST"
    assert_eq "/tmp/custom-docker-cfg" "$(cat "$docker_config_log")" "setup-telemetry forwarded DOCKER_CONFIG"
  else
    # Root runner (EUID=0) on github-hosted can install missing bpftrace via apt-get without sudo.
    rm -f "$bin/bpftrace" "$out"
    cat >"$bin/apt-get" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf "%s\n" "\$*" >>"$apt_log"
if [ "\${1:-}" = install ]; then
  cat >"$bin/bpftrace" <<'BPF'
#!/usr/bin/env bash
[ "\${1:-}" = "--info" ] && exit 0
exit 64
BPF
  chmod +x "$bin/bpftrace"
fi
EOF
    chmod +x "$bin/apt-get"

    if ! command -v bpftrace >/dev/null 2>&1; then
      PATH="$bin:/usr/bin:/bin" \
        RUNNER_ENVIRONMENT=github-hosted \
        GITHUB_OUTPUT="$out" \
        TELEMETRY_MODE=required \
        bash "$ROOT/scripts/setup-telemetry.sh"

      assert_eq "run-as-root=false" "$(cat "$out")" "root telemetry run-as-root"
      assert_file_contains "$apt_log" "update"
      assert_file_contains "$apt_log" "install --yes --no-install-recommends bpftrace"
    fi
  fi
}

run_case "plan-limier passes --plan-only and inputs" test_plan_limier_passes_plan_only_and_inputs
run_case "plan-limier rejects old binaries without --plan-only" test_plan_limier_rejects_old_binary_without_plan_only
run_case "plan-limier fetches missing PR commits including moved PR ref" test_plan_limier_fetches_missing_pr_commits_including_moved_pr_ref
run_case "plan-limier rejects ambient ref overrides on PR events" test_plan_limier_rejects_ambient_ref_overrides_on_pr_event
run_case "scripts reject invalid max-updates values" test_scripts_reject_invalid_max_updates
run_case "scripts reject unsafe output-dir paths" test_scripts_reject_unsafe_output_dir
run_case "write-fallback-rerun wipes stale outputs and writes pr.txt" test_write_fallback_rerun_wipes_stale_outputs_and_writes_pr_number
run_case "write-fallback-rerun rejects multiline pr_number injection" test_write_fallback_rerun_rejects_multiline_pr_number_injection
run_case "run-limier maps inputs and resolved SHAs" test_run_limier_maps_inputs_and_resolved_shas_to_cli_args
run_case "run-limier preserves CI environment under sudo" test_run_limier_preserves_required_ci_environment_under_sudo
run_case "telemetry off skips host setup" test_setup_telemetry_off_skips_host_setup
run_case "telemetry rejects unknown mode" test_setup_telemetry_rejects_unknown_mode
run_case "telemetry required forwards docker env and supports root install" test_setup_telemetry_required_forwards_docker_env_and_handles_root
run_case "install uses local binary override" test_install_limier_uses_local_binary_override
run_case "install verifies release checksum manifest" test_install_limier_verifies_release_checksum_manifest
run_case "install API fallback handles large payload without SIGPIPE" test_install_limier_api_fallback_handles_large_payload_without_sigpipe
run_case "install requires checksum by default" test_install_limier_requires_checksum_by_default
run_case "install prefers pinned checksums" test_install_limier_prefers_pinned_checksums
run_case "install rejects non-tag versions" test_install_limier_rejects_non_tag_versions

printf "all tests passed\n"
