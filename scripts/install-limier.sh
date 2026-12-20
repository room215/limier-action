#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool_dir="${RUNNER_TEMP:-/tmp}/limier-action/bin"
mkdir -p "$tool_dir"

cleanup_paths=()
cleanup() {
  if [ "${#cleanup_paths[@]}" -eq 0 ]; then
    return
  fi
  for path in "${cleanup_paths[@]}"; do
    rm -rf "$path"
  done
}
trap cleanup EXIT

die() {
  echo "$*" >&2
  exit 1
}

warn() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "::warning::$*"
  else
    echo "warning: $*" >&2
  fi
}

bool_input() {
  case "$(printf "%s" "${1:-}" | tr '[:upper:]' '[:lower:]')" in
    true | 1 | yes) echo true ;;
    false | 0 | no | "") echo false ;;
    *) die "Unsupported boolean value for $2: $1" ;;
  esac
}

normalize_version() {
  case "$1" in
    latest | v*) printf "%s\n" "$1" ;;
    [0-9]*.[0-9]*.[0-9]*) printf "v%s\n" "$1" ;;
    *) printf "%s\n" "$1" ;;
  esac
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
    return
  fi
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
    return
  fi

  die "Unable to verify checksum: neither sha256sum nor shasum is available"
}

verify_expected_checksum() {
  local archive_path="$1"
  local expected="$2"
  local actual expected_lc actual_lc

  if [[ "$expected" == *$'\n'* || "$expected" == *$'\r'* || ! "$expected" =~ ^[0-9a-fA-F]{64}$ ]]; then
    die "Invalid Limier SHA-256 checksum: expected 64 hexadecimal characters"
  fi

  actual="$(sha256_file "$archive_path")"
  expected_lc="$(printf "%s" "$expected" | tr 'A-F' 'a-f')"
  actual_lc="$(printf "%s" "$actual" | tr 'A-F' 'a-f')"

  if [ "$actual_lc" != "$expected_lc" ]; then
    die "Limier archive checksum mismatch: expected $expected_lc, got $actual_lc"
  fi
}

checksum_from_manifest() {
  local manifest_path="$1"
  local archive_name="$2"

  awk -v archive="$archive_name" '
    NF >= 2 {
      name = $NF
      sub(/^\*/, "", name)
      sub(/^\.\//, "", name)
      if (name == archive) {
        print $1
        exit
      }
    }
  ' "$manifest_path"
}

download_checksum_manifest() {
  local release_url="$1"
  local version="$2"
  local manifest_path="$3"
  local candidates=(
    "$release_url/SHA256SUMS"
    "$release_url/checksums.txt"
    "$release_url/limier_${version}_checksums.txt"
  )
  local url

  for url in "${candidates[@]}"; do
    if curl -fsSL --retry 3 --retry-delay 2 "$url" -o "$manifest_path"; then
      return 0
    fi
  done

  return 1
}

resolve_latest_version() {
  local effective_url tag
  effective_url="$(curl -fsSLI --retry 3 --retry-delay 2 -o /dev/null -w '%{url_effective}' https://github.com/room215/limier/releases/latest 2>/dev/null || true)"
  case "$effective_url" in
    */releases/tag/*)
      tag="${effective_url##*/releases/tag/}"
      if [ -n "$tag" ]; then
        printf "%s\n" "$tag"
        return 0
      fi
      ;;
  esac

  local curl_args=(-fsSL --retry 3 --retry-delay 2)
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  local api_response
  api_response="$(curl "${curl_args[@]}" https://api.github.com/repos/room215/limier/releases/latest)"
  awk '
    !found && match($0, /"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"/) {
      s = substr($0, RSTART, RLENGTH)
      sub(/^"tag_name"[[:space:]]*:[[:space:]]*"/, "", s)
      sub(/"$/, "", s)
      print s
      found = 1
    }
  ' <<<"$api_response"
}

verify_archive_checksum() {
  local archive_path="$1"
  local archive_name="$2"
  local release_url="$3"
  local version="$4"
  local require_checksum="$5"
  local manifest_path expected

  if [ -n "${LIMIER_SHA256:-}" ]; then
    verify_expected_checksum "$archive_path" "$LIMIER_SHA256"
    return
  fi

  # Checksums shipped with the action prove origin, not only download integrity.
  local pinned_manifest="$script_dir/../checksums/${version}.SHA256SUMS"
  if [ -f "$pinned_manifest" ]; then
    expected="$(checksum_from_manifest "$pinned_manifest" "$archive_name")"
    if [ -z "$expected" ]; then
      die "Pinned checksum manifest for $version has no entry for $archive_name"
    fi
    verify_expected_checksum "$archive_path" "$expected"
    return
  fi

  manifest_path="$(mktemp "${RUNNER_TEMP:-/tmp}/limier-checksums.XXXXXX")"
  cleanup_paths+=("$manifest_path")
  if download_checksum_manifest "$release_url" "$version" "$manifest_path"; then
    expected="$(checksum_from_manifest "$manifest_path" "$archive_name")"
    if [ -n "$expected" ]; then
      verify_expected_checksum "$archive_path" "$expected"
      return
    fi

    if [ "$require_checksum" = true ]; then
      die "Checksum manifest did not contain an entry for $archive_name"
    fi
    warn "Checksum manifest did not contain an entry for $archive_name; continuing without archive verification"
    return
  fi

  if [ "$require_checksum" = true ]; then
    die "Unable to verify Limier archive: no checksum was provided and no release checksum manifest was found"
  fi

  warn "Limier archive was downloaded without checksum verification; set limier-sha256 or require-checksum when checksum manifests are available"
}

if [ -n "${LIMIER_BINARY:-}" ]; then
  install -m 0755 "$LIMIER_BINARY" "$tool_dir/limier"
else
  require_checksum="$(bool_input "${LIMIER_REQUIRE_CHECKSUM:-true}" "require-checksum")"
  if [ -z "${LIMIER_VERSION:-}" ]; then
    die "limier-version is empty; set a release tag such as v0.5.0, or latest"
  fi
  version="$(normalize_version "$LIMIER_VERSION")"
  if [ "$version" = "latest" ]; then
    version="$(resolve_latest_version)"
  fi

  if [ -z "$version" ]; then
    die "Unable to resolve Limier release version"
  fi
  # The version becomes part of a file path and URLs, so allow tag characters only.
  if [[ "$version" == *$'\n'* || "$version" == *$'\r'* || ! "$version" =~ ^v[0-9A-Za-z._-]+$ ]]; then
    die "Unsupported Limier version: $version"
  fi

  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) die "Unsupported operating system: $(uname -s)" ;;
  esac

  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *) die "Unsupported architecture: $(uname -m)" ;;
  esac

  archive="limier_${version}_${os}_${arch}.tar.gz"
  release_url="https://github.com/room215/limier/releases/download/${version}"
  url="${release_url}/${archive}"
  tmp="$(mktemp "${RUNNER_TEMP:-/tmp}/limier-archive.XXXXXX")"
  extract_dir="$(mktemp -d "${RUNNER_TEMP:-/tmp}/limier-extract.XXXXXX")"
  cleanup_paths+=("$tmp" "$extract_dir")

  curl -fsSL --retry 3 --retry-delay 2 "$url" -o "$tmp"
  verify_archive_checksum "$tmp" "$archive" "$release_url" "$version" "$require_checksum"

  tar -xzf "$tmp" -C "$extract_dir"
  if [ ! -f "$extract_dir/limier" ] || [ -L "$extract_dir/limier" ]; then
    die "Downloaded Limier archive did not contain a limier binary at its root"
  fi
  install -m 0755 "$extract_dir/limier" "$tool_dir/limier"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$tool_dir" >> "$GITHUB_PATH"
fi

"$tool_dir/limier" version
