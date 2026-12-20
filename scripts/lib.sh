#!/usr/bin/env bash
# Shared validation and cleanup helpers for limier-action scripts.

is_positive_int() {
  local value="$1"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* && "$value" =~ ^[1-9][0-9]*$ ]]
}

validate_positive_int() {
  local value="$1"
  local label="$2"
  if ! is_positive_int "$value"; then
    echo "Unsupported ${label} value: ${value}; expected a positive integer" >&2
    exit 1
  fi
}

validate_git_sha() {
  local value="$1"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* && "$value" =~ ^[0-9a-fA-F]{40,64}$ ]]
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf "%s" "$s"
}

# Reject unsafe, root/current-dir, traversal, or symlinked output directories
# (including any symlink already inside the output directory) so privileged
# execution, chown, and fallback cleanup cannot escape the intended directory.
ensure_safe_output_dir() {
  local dir="$1"
  if [ -z "$dir" ]; then
    echo "Output directory path is empty" >&2
    exit 1
  fi

  case "$dir" in
    *$'\n'* | *$'\r'*)
      echo "Refusing output directory path containing newline characters" >&2
      exit 1
      ;;
    -*)
      echo "Refusing output directory starting with '-': $dir" >&2
      exit 1
      ;;
  esac

  case "/$dir/" in
    */../*)
      echo "Refusing output directory with '..' traversal component: $dir" >&2
      exit 1
      ;;
  esac

  local current=""
  local rest="$dir"
  if [[ "$rest" == /* ]]; then
    current="/"
    rest="${rest#/}"
  fi

  local os_name
  os_name="$(uname -s 2>/dev/null || echo unknown)"

  local IFS='/'
  local raw_parts=()
  read -r -a raw_parts <<<"$rest"
  local parts=()
  local part
  for part in ${raw_parts[@]+"${raw_parts[@]}"}; do
    if [ -z "$part" ] || [ "$part" = "." ]; then
      continue
    fi
    parts+=("$part")
  done

  if [ "${#parts[@]}" -eq 0 ]; then
    echo "Refusing root or current-directory output path: $dir" >&2
    exit 1
  fi

  local idx last_idx
  last_idx="$((${#parts[@]} - 1))"
  for idx in "${!parts[@]}"; do
    part="${parts[$idx]}"
    if [ -z "$current" ]; then
      current="$part"
    elif [ "$current" = "/" ]; then
      current="/$part"
    else
      current="${current}/${part}"
    fi

    if [ -L "$current" ]; then
      # On macOS, /tmp and /var are OS-managed symlinks to /private/{tmp,var}.
      # Allow them only as non-leaf ancestors for absolute temp paths.
      if [ "$os_name" = "Darwin" ] && [ "$idx" -lt "$last_idx" ] &&
        { [ "$current" = "/tmp" ] || [ "$current" = "/var" ]; }; then
        continue
      fi
      echo "Refusing symlinked path component in output directory: $current" >&2
      exit 1
    fi
    if [ -e "$current" ] && [ ! -d "$current" ]; then
      echo "Output directory path component is not a directory: $current" >&2
      exit 1
    fi
  done

  if [ -d "$dir" ]; then
    local found_symlink=""
    while IFS= read -r -d '' found_symlink; do
      echo "Refusing symlink inside output directory: $found_symlink" >&2
      exit 1
    done < <(find "$dir" -type l -print0 2>/dev/null)
  fi
}

clean_output_dir_artifacts() {
  local dir="$1"
  rm -rf -- "$dir/updates" "$dir/evidence"
  rm -f -- \
    "$dir/report.json" \
    "$dir/summary.md" \
    "$dir/build-summary.md" \
    "$dir/comment.md" \
    "$dir/status.json" \
    "$dir/pr.txt"
}
