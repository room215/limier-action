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

docker_env=()
for name in DOCKER_HOST DOCKER_CONFIG; do
  if [ -n "${!name+x}" ]; then
    docker_env+=("$name=${!name}")
  fi
done

if [ "$run_as_root" = true ] && [ "${#docker_env[@]}" -gt 0 ]; then
  if ! sudo -n env "${docker_env[@]}" docker info >/dev/null 2>&1; then
    die "Required telemetry needs access to the Docker daemon"
  fi
elif ! run_privileged docker info >/dev/null 2>&1; then
  die "Required telemetry needs access to the Docker daemon"
fi

if ! command -v bpftrace >/dev/null 2>&1; then
  if [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
    die "Required telemetry needs bpftrace installed on this runner"
  fi
  if { [ "$run_as_root" != true ] && [ "${EUID:-$(id -u)}" -ne 0 ]; } || ! command -v apt-get >/dev/null 2>&1; then
    die "Unable to install bpftrace on this GitHub-hosted runner"
  fi

  run_privileged apt-get update
  run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends bpftrace
fi

if ! run_privileged bpftrace --info >/dev/null; then
  die "bpftrace is installed but required telemetry is unavailable"
fi

echo "run-as-root=$run_as_root" >>"${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
