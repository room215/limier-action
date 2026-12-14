#!/usr/bin/env bash
set -euo pipefail

requested="${DEPENDENCY_FILES_CHANGED:-auto}"
regex="${DEPENDENCY_FILE_REGEX:-}"

case "$requested" in
  true | false | unknown | auto | "") ;;
  *)
    echo "Unsupported dependency-files-changed value: $requested" >&2
    exit 1
    ;;
esac

is_pull_request=false
if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && [ -n "${PULL_REQUEST_BASE_SHA:-}" ]; then
  is_pull_request=true
fi

# limier ci github diffs against the base commit (also for grouped Dependabot
# updates), so a shallow checkout needs it. Best effort: when the commit is
# missing and Limier needs it, Limier reports rerun.
if [ "$is_pull_request" = true ] &&
  command -v git >/dev/null 2>&1 &&
  git rev-parse --git-dir >/dev/null 2>&1 &&
  ! git cat-file -e "${PULL_REQUEST_BASE_SHA}^{commit}" 2>/dev/null; then
  git fetch --no-tags --depth=1 origin "${PULL_REQUEST_BASE_SHA}" ||
    echo "::warning::Could not fetch pull request base commit ${PULL_REQUEST_BASE_SHA}"
fi

case "$requested" in
  true | false | unknown)
    echo "changed=$requested" >> "$GITHUB_OUTPUT"
    exit 0
    ;;
esac

if [ "$is_pull_request" = false ]; then
  echo "changed=unknown" >> "$GITHUB_OUTPUT"
  exit 0
fi

# --no-renames lists both sides of a rename; quotePath=false keeps non-ASCII
# paths unquoted so the regex can match them.
if ! changed_files="$(git -c core.quotePath=false diff --no-renames --name-only "${PULL_REQUEST_BASE_SHA}" HEAD)"; then
  echo "::warning::Could not diff against pull request base commit ${PULL_REQUEST_BASE_SHA}"
  echo "changed=unknown" >> "$GITHUB_OUTPUT"
  exit 0
fi

if grep -Eq "$regex" <<<"$changed_files"; then
  echo "changed=true" >> "$GITHUB_OUTPUT"
else
  echo "changed=false" >> "$GITHUB_OUTPUT"
fi
