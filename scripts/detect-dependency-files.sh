#!/usr/bin/env bash
set -euo pipefail

requested="${DEPENDENCY_FILES_CHANGED:-auto}"
regex="${DEPENDENCY_FILE_REGEX:-}"

case "$requested" in
  true | false | unknown)
    echo "changed=$requested" >> "$GITHUB_OUTPUT"
    exit 0
    ;;
  auto | "")
    ;;
  *)
    echo "Unsupported dependency-files-changed value: $requested" >&2
    exit 1
    ;;
esac

if [ "${GITHUB_EVENT_NAME:-}" != "pull_request" ] || [ -z "${PULL_REQUEST_BASE_SHA:-}" ]; then
  echo "changed=unknown" >> "$GITHUB_OUTPUT"
  exit 0
fi

if ! git cat-file -e "${PULL_REQUEST_BASE_SHA}^{commit}" 2>/dev/null; then
  git fetch --no-tags --depth=1 origin "${PULL_REQUEST_BASE_SHA}"
fi

changed_files="$(git diff --name-only "${PULL_REQUEST_BASE_SHA}" HEAD)"
if grep -Eq "$regex" <<<"$changed_files"; then
  echo "changed=true" >> "$GITHUB_OUTPUT"
else
  echo "changed=false" >> "$GITHUB_OUTPUT"
fi
