#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$script_dir/lib.sh"

output_dir="${OUTPUT_DIR:-out/limier}"
fail_on="${FAIL_ON:-block,rerun}"
telemetry_mode="$(printf "%s" "${TELEMETRY_MODE:-required}" | tr '[:upper:]' '[:lower:]')"

case "$telemetry_mode" in
  required | off) ;;
  *) echo "Unsupported telemetry mode: $telemetry_mode; use required or off" >&2; exit 1 ;;
esac

if [ -n "${MAX_UPDATES:-}" ]; then
  validate_positive_int "$MAX_UPDATES" "max-updates"
fi

ensure_safe_output_dir "$output_dir"
clean_output_dir_artifacts "$output_dir"

# Capture --help first to avoid SIGPIPE under pipefail when grep -q exits early.
help_output="$(limier ci github --help 2>&1 || true)"
if ! grep -Fq -- "--plan-only" <<<"$help_output"; then
  echo "Installed Limier binary does not support --plan-only; limier-action@v2 requires Limier v0.5.0 or later." >&2
  exit 1
fi

base_sha="${PULL_REQUEST_BASE_SHA:-}"
head_sha="${PULL_REQUEST_HEAD_SHA:-}"
pr_number="${PULL_REQUEST_NUMBER:-}"
explicit_base_ref="${LIMIER_CI_BASE_REF:-}"
explicit_head_ref="${LIMIER_CI_HEAD_REF:-}"
explicit_repo="${LIMIER_CI_REPO:-}"

# Prevent accidental ambient ref env vars from silently replacing PR event SHAs.
# Explicit ref overrides on a PR event are only allowed as a complete pair together
# with an explicit LIMIER_CI_REPO (for synthetic repository tests).
if [ -n "$base_sha" ] || [ -n "$head_sha" ]; then
  if [ -n "$explicit_base_ref" ] || [ -n "$explicit_head_ref" ]; then
    if [ -z "$explicit_repo" ]; then
      echo "Ambient LIMIER_CI_BASE_REF/LIMIER_CI_HEAD_REF cannot override pull request event SHAs without an explicit LIMIER_CI_REPO" >&2
      exit 1
    fi
    if [ -z "$explicit_base_ref" ] || [ -z "$explicit_head_ref" ]; then
      echo "LIMIER_CI_BASE_REF and LIMIER_CI_HEAD_REF must both be set when overriding pull request refs" >&2
      exit 1
    fi
  fi
fi

# Fetch missing pull request base/head commits on demand when Limier is inspecting
# PR SHAs (skip when caller explicitly supplied LIMIER_CI_BASE_REF / LIMIER_CI_HEAD_REF).
repo_dir="${explicit_repo:-.}"

if [ -z "$explicit_base_ref" ] &&
  [ -z "$explicit_head_ref" ] &&
  { [ -n "$base_sha" ] || [ -n "$head_sha" ]; } &&
  command -v git >/dev/null 2>&1 &&
  git -C "$repo_dir" rev-parse --git-dir >/dev/null 2>&1; then
  depth_args=()
  if [ "$(git -C "$repo_dir" rev-parse --is-shallow-repository 2>/dev/null || echo false)" = "true" ]; then
    depth_args=(--depth=1)
  fi

  if [ -n "$base_sha" ]; then
    if ! validate_git_sha "$base_sha"; then
      echo "Invalid PULL_REQUEST_BASE_SHA: $base_sha" >&2
      exit 1
    fi
    if ! git -C "$repo_dir" cat-file -e "${base_sha}^{commit}" 2>/dev/null; then
      git -C "$repo_dir" fetch --no-tags ${depth_args[@]+"${depth_args[@]}"} origin "$base_sha" ||
        echo "::warning::Could not fetch pull request base commit ${base_sha}"
    fi
  fi

  if [ -n "$head_sha" ]; then
    if ! validate_git_sha "$head_sha"; then
      echo "Invalid PULL_REQUEST_HEAD_SHA: $head_sha" >&2
      exit 1
    fi
    if ! git -C "$repo_dir" cat-file -e "${head_sha}^{commit}" 2>/dev/null; then
      if [ -n "$pr_number" ] && printf "%s\n" "$pr_number" | grep -Eq '^[1-9][0-9]*$'; then
        git -C "$repo_dir" fetch --no-tags ${depth_args[@]+"${depth_args[@]}"} origin "refs/pull/${pr_number}/head" || true
      fi
      # Recheck after fetching refs/pull/<N>/head: if the PR advanced after event creation,
      # the symbolic ref fetch succeeds without delivering the original head SHA.
      if ! git -C "$repo_dir" cat-file -e "${head_sha}^{commit}" 2>/dev/null; then
        git -C "$repo_dir" fetch --no-tags ${depth_args[@]+"${depth_args[@]}"} origin "$head_sha" ||
          echo "::warning::Could not fetch pull request head commit ${head_sha}"
      fi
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
