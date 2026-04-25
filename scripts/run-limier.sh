#!/usr/bin/env bash
set -euo pipefail

output_dir="${OUTPUT_DIR:-out/limier}"
fail_on="${FAIL_ON:-block,rerun}"

args=(ci github --output-dir "$output_dir" --fail-on "$fail_on")

if [ -n "${LIMIER_CI_DEPENDENCY_FILES_CHANGED:-}" ]; then
  args+=(--dependency-files-changed "$LIMIER_CI_DEPENDENCY_FILES_CHANGED")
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

limier "${args[@]}"
