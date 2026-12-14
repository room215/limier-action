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

# Read the regex from action.yml so the tests check the real default.
action_default_regex() {
  awk '
    /^  dependency-file-regex:/ { found = 1; next }
    found && /^    default: / {
      sub(/^    default: \047/, "")
      sub(/\047$/, "")
      print
      exit
    }
  ' "$ROOT/action.yml"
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

test_detect_dependency_files_explicit_values() {
  local tmp out

  for value in true false unknown; do
    tmp="$(mktemp -d "$TEST_TMP_ROOT/detect-explicit.XXXXXX")"
    out="$tmp/github_output"

    GITHUB_OUTPUT="$out" \
      DEPENDENCY_FILES_CHANGED="$value" \
      bash "$ROOT/scripts/detect-dependency-files.sh"

    assert_eq "changed=$value" "$(cat "$out")" "explicit dependency-files-changed=$value"
  done
}

test_detect_dependency_files_rejects_invalid_value() {
  local tmp out err

  tmp="$(mktemp -d "$TEST_TMP_ROOT/detect-invalid.XXXXXX")"
  out="$tmp/github_output"
  err="$tmp/stderr"

  if GITHUB_OUTPUT="$out" DEPENDENCY_FILES_CHANGED=treu bash "$ROOT/scripts/detect-dependency-files.sh" 2>"$err"; then
    fail "invalid dependency-files-changed value unexpectedly succeeded"
  fi

  assert_file_contains "$err" "Unsupported dependency-files-changed value: treu"
}

test_detect_dependency_files_auto_from_git_diff() {
  local repo base out

  repo="$(mktemp -d "$TEST_TMP_ROOT/detect-git.XXXXXX")"
  git -C "$repo" init -q
  git -C "$repo" config user.email limier@example.test
  git -C "$repo" config user.name "Limier Test"
  printf "hello\n" >"$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" commit -q -m initial
  base="$(git -C "$repo" rev-parse HEAD)"

  printf '{"dependencies":{"left-pad":"1.0.0"}}\n' >"$repo/package.json"
  git -C "$repo" add package.json
  git -C "$repo" commit -q -m dependency-change

  local default_regex
  default_regex="$(action_default_regex)"

  out="$repo/github_output_dep"
  (
    cd "$repo"
    GITHUB_OUTPUT="$out" \
      DEPENDENCY_FILES_CHANGED=auto \
      DEPENDENCY_FILE_REGEX="$default_regex" \
      GITHUB_EVENT_NAME=pull_request \
      PULL_REQUEST_BASE_SHA="$base" \
      bash "$ROOT/scripts/detect-dependency-files.sh"
  )
  assert_eq "changed=true" "$(cat "$out")" "dependency file diff"

  git -C "$repo" reset -q --hard "$base"
  printf '[project]\nname = "demo"\n' >"$repo/pyproject.toml"
  git -C "$repo" add pyproject.toml
  git -C "$repo" commit -q -m pyproject-change

  out="$repo/github_output_pyproject"
  (
    cd "$repo"
    GITHUB_OUTPUT="$out" \
      DEPENDENCY_FILES_CHANGED=auto \
      DEPENDENCY_FILE_REGEX="$default_regex" \
      GITHUB_EVENT_NAME=pull_request \
      PULL_REQUEST_BASE_SHA="$base" \
      bash "$ROOT/scripts/detect-dependency-files.sh"
  )
  assert_eq "changed=true" "$(cat "$out")" "pyproject.toml dependency diff"

  git -C "$repo" reset -q --hard "$base"
  mkdir -p "$repo/docs"
  printf "notes\n" >"$repo/docs/readme.md"
  git -C "$repo" add docs/readme.md
  git -C "$repo" commit -q -m docs-change

  out="$repo/github_output_docs"
  (
    cd "$repo"
    GITHUB_OUTPUT="$out" \
      DEPENDENCY_FILES_CHANGED=auto \
      DEPENDENCY_FILE_REGEX="$default_regex" \
      GITHUB_EVENT_NAME=pull_request \
      PULL_REQUEST_BASE_SHA="$base" \
      bash "$ROOT/scripts/detect-dependency-files.sh"
  )
  assert_eq "changed=false" "$(cat "$out")" "non-dependency file diff"

  # Files that limier's git-diff parser reviews must also trigger the action.
  local file
  for file in .npmrc uv.lock npm-shrinkwrap.json pip.conf .cargo/config.toml requirements/dev.txt dev-requirements.txt Requirements.TXT go.mod "naïve/requirements.txt"; do
    git -C "$repo" reset -q --hard "$base"
    mkdir -p "$repo/$(dirname "$file")"
    printf "x\n" >"$repo/$file"
    git -C "$repo" add "$file"
    git -C "$repo" commit -q -m "change $file"

    out="$repo/github_output_parser_file"
    rm -f "$out"
    (
      cd "$repo"
      GITHUB_OUTPUT="$out" \
        DEPENDENCY_FILES_CHANGED=auto \
        DEPENDENCY_FILE_REGEX="$default_regex" \
        GITHUB_EVENT_NAME=pull_request \
        PULL_REQUEST_BASE_SHA="$base" \
        bash "$ROOT/scripts/detect-dependency-files.sh"
    )
    assert_eq "changed=true" "$(cat "$out")" "$file dependency diff"
  done
}

test_detect_dependency_files_sees_renames_out_of_limier_config() {
  local repo base out

  repo="$(mktemp -d "$TEST_TMP_ROOT/detect-rename.XXXXXX")"
  git -C "$repo" init -q
  git -C "$repo" config user.email limier@example.test
  git -C "$repo" config user.name "Limier Test"
  mkdir -p "$repo/.limier"
  printf "version: 1\n" >"$repo/.limier/rules.yml"
  git -C "$repo" add .limier/rules.yml
  git -C "$repo" commit -q -m initial
  base="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" mv .limier/rules.yml rules-old.yml
  git -C "$repo" commit -q -m rename

  out="$repo/github_output"
  (
    cd "$repo"
    GITHUB_OUTPUT="$out" \
      DEPENDENCY_FILE_REGEX="$(action_default_regex)" \
      GITHUB_EVENT_NAME=pull_request \
      PULL_REQUEST_BASE_SHA="$base" \
      bash "$ROOT/scripts/detect-dependency-files.sh"
  )
  assert_eq "changed=true" "$(cat "$out")" "rename out of .limier/"
}

test_detect_dependency_files_survives_missing_base_commit() {
  local repo missing out value

  repo="$(mktemp -d "$TEST_TMP_ROOT/detect-missing-base.XXXXXX")"
  git -C "$repo" init -q
  git -C "$repo" config user.email limier@example.test
  git -C "$repo" config user.name "Limier Test"
  git -C "$repo" commit -q --allow-empty -m initial
  missing=0123456789abcdef0123456789abcdef01234567

  # No origin remote: the fetch fails, but the step must still report a value.
  for value in true unknown auto; do
    out="$repo/github_output_$value"
    (
      cd "$repo"
      GITHUB_OUTPUT="$out" \
        DEPENDENCY_FILES_CHANGED="$value" \
        DEPENDENCY_FILE_REGEX="$(action_default_regex)" \
        GITHUB_EVENT_NAME=pull_request \
        PULL_REQUEST_BASE_SHA="$missing" \
        bash "$ROOT/scripts/detect-dependency-files.sh" >/dev/null 2>&1
    ) || fail "detect failed for dependency-files-changed=$value with a missing base commit"
  done

  assert_eq "changed=true" "$(cat "$repo/github_output_true")" "explicit true with missing base"
  assert_eq "changed=unknown" "$(cat "$repo/github_output_unknown")" "explicit unknown with missing base"
  assert_eq "changed=unknown" "$(cat "$repo/github_output_auto")" "auto with missing base"
}

test_run_limier_maps_inputs_to_cli_args() {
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

  PATH="$bin:$PATH" \
    FAKE_LIMIER_ARGS="$args_file" \
    OUTPUT_DIR=custom/out \
    FAIL_ON=needs_review,block \
    LIMIER_CI_DEPENDENCY_FILES_CHANGED=true \
    LIMIER_CI_ECOSYSTEM=npm \
    LIMIER_CI_PACKAGE=left-pad \
    LIMIER_CI_CURRENT=1.0.0 \
    LIMIER_CI_CANDIDATE=1.1.0 \
    FIXTURE=fixtures/app \
    SCENARIO=scenarios/app.yml \
    RULES=rules/default.yml \
    bash "$ROOT/scripts/run-limier.sh"

  cat >"$expected" <<'EOF'
ci
github
--output-dir
custom/out
--fail-on
needs_review,block
--telemetry-mode
required
--dependency-files-changed
true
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
EOF

  diff -u "$expected" "$args_file"
}

test_run_limier_preserves_required_ci_environment_under_sudo() {
  local tmp bin args_file output_value log_value docker_value chown_log

  tmp="$(mktemp -d "$TEST_TMP_ROOT/run-limier-root.XXXXXX")"
  bin="$tmp/bin"
  args_file="$tmp/args"
  output_value="$tmp/github_output_value"
  log_value="$tmp/log_level_value"
  docker_value="$tmp/docker_host_value"
  chown_log="$tmp/chown_log"
  mkdir -p "$bin"

  cat >"$bin/limier" <<EOF
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$tmp/out"
printf "%s\n" "\$@" >"$args_file"
printf "%s\n" "\${GITHUB_OUTPUT:-}" >"$output_value"
printf "%s\n" "\${LIMIER_LOG_LEVEL:-}" >"$log_value"
printf "%s\n" "\${DOCKER_HOST:-}" >"$docker_value"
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
    GITHUB_OUTPUT="$tmp/github_output" \
    LIMIER_LOG_LEVEL=debug \
    DOCKER_HOST=unix:///custom/docker.sock \
    bash "$ROOT/scripts/run-limier.sh"

  assert_file_contains "$args_file" "--telemetry-mode"
  assert_file_contains "$args_file" "required"
  assert_eq "$tmp/github_output" "$(cat "$output_value")" "root GITHUB_OUTPUT"
  assert_eq "debug" "$(cat "$log_value")" "root LIMIER_LOG_LEVEL"
  assert_eq "unix:///custom/docker.sock" "$(cat "$docker_value")" "root DOCKER_HOST"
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
  local tmp platform version archive archive_path build_dir bin curl_bin checksum manifest installed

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
    -o)
      out="$2"
      shift 2
      ;;
    -w)
      write_out="$2"
      shift 2
      ;;
    -H)
      shift 2
      ;;
    --retry | --retry-delay)
      shift 2
      ;;
    --retry=* | --retry-delay=*)
      echo "option $1: is unknown" >&2
      exit 2
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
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
    -o)
      out="$2"
      shift 2
      ;;
    -H | -w | --retry | --retry-delay)
      shift 2
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
  esac
done

case "$url" in
  https://github.com/room215/limier/releases/download/v1.2.3/*.tar.gz)
    cp "${FAKE_ARCHIVE:?}" "$out"
    ;;
  *)
    exit 22
    ;;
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
  [ -f "$ROOT/checksums/${version}.SHA256SUMS" ] || fail "no pinned checksums for default version $version"
  archive="limier_${version}_${platform}.tar.gz"
  archive_path="$tmp/$archive"
  build_dir="$tmp/build"
  bin="$tmp/bin"
  manifest="$tmp/SHA256SUMS"
  err="$tmp/stderr"
  mkdir -p "$build_dir" "$bin"

  # A forged archive with a matching release manifest must still fail, because
  # the checksums shipped with the action win.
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

  if RUNNER_TEMP="$tmp/runner" LIMIER_VERSION="../checksums/v0.4.1" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted a version with a path in it"
  fi
  assert_file_contains "$err" "Unsupported Limier version"

  if RUNNER_TEMP="$tmp/runner" LIMIER_VERSION="" \
    bash "$ROOT/scripts/install-limier.sh" >/dev/null 2>"$err"; then
    fail "install accepted an empty version"
  fi
  assert_file_contains "$err" "limier-version is empty"
}

run_case "detect explicit dependency-file values" test_detect_dependency_files_explicit_values
run_case "detect rejects invalid dependency-file value" test_detect_dependency_files_rejects_invalid_value
run_case "detect auto mode from git diff" test_detect_dependency_files_auto_from_git_diff
run_case "detect sees renames out of .limier/" test_detect_dependency_files_sees_renames_out_of_limier_config
run_case "detect survives a missing base commit" test_detect_dependency_files_survives_missing_base_commit
run_case "run-limier maps action inputs" test_run_limier_maps_inputs_to_cli_args
run_case "run-limier preserves CI environment under sudo" test_run_limier_preserves_required_ci_environment_under_sudo
run_case "telemetry off skips host setup" test_setup_telemetry_off_skips_host_setup
run_case "telemetry rejects unknown mode" test_setup_telemetry_rejects_unknown_mode
run_case "install uses local binary override" test_install_limier_uses_local_binary_override
run_case "install verifies release checksum manifest" test_install_limier_verifies_release_checksum_manifest
run_case "install requires checksum by default" test_install_limier_requires_checksum_by_default
run_case "install prefers pinned checksums" test_install_limier_prefers_pinned_checksums
run_case "install rejects non-tag versions" test_install_limier_rejects_non_tag_versions

printf "all tests passed\n"
