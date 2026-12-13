#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "$*" >&2
  exit 1
}

mode="$(printf "%s" "${TELEMETRY_MODE:-required}" | tr '[:upper:]' '[:lower:]')"
case "$mode" in
  required | off) ;;
  *) die "Unsupported telemetry mode: $mode; use required or off" ;;
esac

if [ "$mode" = off ]; then
  echo "run-as-root=false" >>"${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
  exit 0
fi

if [ "$(uname -s)" != Linux ]; then
  die "Required telemetry needs a Linux runner"
fi
if [ ! -f /sys/fs/cgroup/cgroup.controllers ]; then
  die "Required telemetry needs cgroup v2"
fi
if ! command -v docker >/dev/null 2>&1; then
  die "Required telemetry needs Docker"
fi

run_as_root=false
if [ "${EUID:-$(id -u)}" -ne 0 ] && sudo -n true >/dev/null 2>&1; then
  run_as_root=true
fi

run_privileged() {
  if [ "$run_as_root" = true ]; then
    sudo -n "$@"
  else
    "$@"
  fi
}

if ! run_privileged docker info >/dev/null 2>&1; then
  die "Required telemetry needs access to the Docker daemon"
fi

if ! command -v bpftrace >/dev/null 2>&1; then
  if [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
    die "Required telemetry needs bpftrace installed on this runner"
  fi
  if [ "$run_as_root" != true ] || ! command -v apt-get >/dev/null 2>&1; then
    die "Unable to install bpftrace on this GitHub-hosted runner"
  fi

  sudo -n apt-get update
  sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends bpftrace
fi

if ! run_privileged bpftrace --info >/dev/null; then
  die "bpftrace is installed but required telemetry is unavailable"
fi

echo "run-as-root=$run_as_root" >>"${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
