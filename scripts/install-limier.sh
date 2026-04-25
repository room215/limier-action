#!/usr/bin/env bash
set -euo pipefail

tool_dir="${RUNNER_TEMP:-/tmp}/limier-action/bin"
mkdir -p "$tool_dir"

if [ -n "${LIMIER_BINARY:-}" ]; then
  install -m 0755 "$LIMIER_BINARY" "$tool_dir/limier"
else
  version="${LIMIER_VERSION:-latest}"
  if [ "$version" = "latest" ]; then
    version="$(
      curl -fsSL https://api.github.com/repos/room215/limier/releases/latest |
        sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' |
        head -n 1
    )"
  fi

  if [ -z "$version" ]; then
    echo "Unable to resolve Limier release version" >&2
    exit 1
  fi

  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *)
      echo "Unsupported operating system: $(uname -s)" >&2
      exit 1
      ;;
  esac

  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *)
      echo "Unsupported architecture: $(uname -m)" >&2
      exit 1
      ;;
  esac

  archive="limier_${version}_${os}_${arch}.tar.gz"
  url="https://github.com/room215/limier/releases/download/${version}/${archive}"
  tmp="${RUNNER_TEMP:-/tmp}/${archive}"

  curl -fsSL "$url" -o "$tmp"
  tar -xzf "$tmp" -C "$tool_dir"
  chmod +x "$tool_dir/limier"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$tool_dir" >> "$GITHUB_PATH"
fi

"$tool_dir/limier" version
