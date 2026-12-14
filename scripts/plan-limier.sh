#!/usr/bin/env bash
set -euo pipefail

output_dir="${OUTPUT_DIR:-out/limier}"
fail_on="${FAIL_ON:-block,rerun}"
telemetry_mode="$(printf "%s" "${TELEMETRY_MODE:-required}" | tr '[:upper:]' '[:lower:]')"

case "$telemetry_mode" in
  required | off) ;;
  *) echo "Unsupported telemetry mode: $telemetry_mode; use required or off" >&2; exit 1 ;;
esac

if ! limier ci github --help 2>&1 | grep -Fq -- "--plan-only"; then
  echo "Installed Limier binary does not support --plan-only; limier-action@v2 requires Limier v0.5.0 or later." >&2
  exit 1
fi

is_pull_request=false
if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] || [ "${GITHUB_EVENT_NAME:-}" = "pull_request_target" ]; then
  is_pull_request=true
fi

# limier ci github diffs pull_request.base.sha against pull_request.head.sha.
# Fetch both commits on demand for shallow checkouts (best effort: if either commit
# remains unavailable, limier ci github fails closed with rerun).
if [ "$is_pull_request" = true ] &&
  command -v git >/dev/null 2>&1 &&
  git rev-parse --git-dir >/dev/null 2>&1; then
  if [ -n "${PULL_REQUEST_BASE_SHA:-}" ] && ! git cat-file -e "${PULL_REQUEST_BASE_SHA}^{commit}" 2>/dev/null; then
    git fetch --no-tags --depth=1 origin "${PULL_REQUEST_BASE_SHA}" ||
      echo "::warning::Could not fetch pull request base commit ${PULL_REQUEST_BASE_SHA}"
  fi
  if [ -n "${PULL_REQUEST_HEAD_SHA:-}" ] && ! git cat-file -e "${PULL_REQUEST_HEAD_SHA}^{commit}" 2>/dev/null; then
    if [ -n "${PULL_REQUEST_NUMBER:-}" ]; then
      git fetch --no-tags --depth=1 origin "refs/pull/${PULL_REQUEST_NUMBER}/head" ||
        git fetch --no-tags --depth=1 origin "${PULL_REQUEST_HEAD_SHA}" ||
        echo "::warning::Could not fetch pull request head commit ${PULL_REQUEST_HEAD_SHA}"
    else
      git fetch --no-tags --depth=1 origin "${PULL_REQUEST_HEAD_SHA}" ||
        echo "::warning::Could not fetch pull request head commit ${PULL_REQUEST_HEAD_SHA}"
    fi
  fi
fi

args=(ci github --plan-only --output-dir "$output_dir" --fail-on "$fail_on" --telemetry-mode "$telemetry_mode")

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

exec limier "${args[@]}"
