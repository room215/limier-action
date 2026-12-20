#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$script_dir/lib.sh"

output_dir="${OUTPUT_DIR:-out/limier}"
fail_on="${FAIL_ON:-block,rerun}"
telemetry_mode="$(printf "%s" "${TELEMETRY_MODE:-required}" | tr '[:upper:]' '[:lower:]')"
run_as_root="$(printf "%s" "${TELEMETRY_RUN_AS_ROOT:-false}" | tr '[:upper:]' '[:lower:]')"

case "$telemetry_mode" in
  required | off) ;;
  *) echo "Unsupported telemetry mode: $telemetry_mode; use required or off" >&2; exit 1 ;;
esac
case "$run_as_root" in
  true | false) ;;
  *) echo "Unsupported telemetry privilege value: $run_as_root; use true or false" >&2; exit 1 ;;
esac

if [ -n "${MAX_UPDATES:-}" ]; then
  validate_positive_int "$MAX_UPDATES" "max-updates"
fi

ensure_safe_output_dir "$output_dir"

args=(ci github --output-dir "$output_dir" --fail-on "$fail_on" --telemetry-mode "$telemetry_mode")

if [ -n "${RESOLVED_BASE_SHA:-}" ]; then
  args+=(--base-ref "$RESOLVED_BASE_SHA")
fi
if [ -n "${RESOLVED_HEAD_SHA:-}" ]; then
  args+=(--head-ref "$RESOLVED_HEAD_SHA")
fi
if [ -n "${LIMIER_CI_ECOSYSTEM:-}" ]; then
  args+=(--ecosystem "$LIMIER_CI_ECOSYSTEM")
fi
if [ -n "${LIMIER_CI_PACKAGE:-}" ]; then
  args+=(--package "$LIMIER_CI_PACKAGE")
fi
if [ -n "${LIMIER_CI_CURRENT:-}" ]; then
  args+=(--current "$LIMIER_CI_CURRENT")
fi
if [ -n "${LIMIER_CI_CANDIDATE:-}" ]; then
  args+=(--candidate "$LIMIER_CI_CANDIDATE")
fi
if [ -n "${FIXTURE:-}" ]; then
  args+=(--fixture "$FIXTURE")
fi
if [ -n "${SCENARIO:-}" ]; then
  args+=(--scenario "$SCENARIO")
fi
if [ -n "${RULES:-}" ]; then
  args+=(--rules "$RULES")
fi
if [ -n "${MAX_UPDATES:-}" ]; then
  args+=(--max-updates "$MAX_UPDATES")
fi

if [ "$run_as_root" = false ]; then
  exec limier "${args[@]}"
fi

limier_path="$(command -v limier)"
mkdir -p -- "$output_dir"
if [ -n "${GITHUB_OUTPUT:-}" ] && [ ! -e "$GITHUB_OUTPUT" ]; then
  : >> "$GITHUB_OUTPUT"
fi

root_env=()
for name in \
  GITHUB_ACTIONS \
  GITHUB_EVENT_NAME \
  GITHUB_EVENT_PATH \
  GITHUB_OUTPUT \
  LIMIER_CI_BASE_REF \
  LIMIER_CI_HEAD_REF \
  LIMIER_CI_REPO \
  LIMIER_LOG_LEVEL \
  LIMIER_LOG_FORMAT \
  LIMIER_WORKSPACE_DIR \
  DOCKER_HOST \
  DOCKER_CONFIG \
  HTTP_PROXY \
  HTTPS_PROXY \
  NO_PROXY \
  http_proxy \
  https_proxy \
  no_proxy \
  SSL_CERT_FILE \
  TMPDIR; do
  if [ -n "${!name+x}" ]; then
    root_env+=("$name=${!name}")
  fi
done

run_status=0
sudo -n env ${root_env[@]+"${root_env[@]}"} "$limier_path" "${args[@]}" || run_status=$?

# Re-verify output_dir containment (no symlinks on path or inside) and use -hR
# (no-dereference) so ownership restoration cannot escape the output directory.
if [ -d "$output_dir" ]; then
  if (ensure_safe_output_dir "$output_dir") >/dev/null 2>&1; then
    sudo -n chown -hR -- "$(id -u):$(id -g)" "$output_dir" || true
  else
    echo "::warning::Skipping ownership restoration for unsafe output directory: ${output_dir}"
  fi
fi

exit "$run_status"
