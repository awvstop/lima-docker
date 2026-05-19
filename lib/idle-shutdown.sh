#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="${LIMA_DOCKER_WRAPPER_CONFIG:-$HOME/.config/lima-docker-wrapper/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  exit 0
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

VM_NAME="${LIMA_DOCKER_VM_NAME:-${VM_NAME:-docker}}"
IDLE_SECONDS="${LIMA_DOCKER_IDLE_SECONDS:-${IDLE_SECONDS:-1800}}"

DOCKER_SOCK="$HOME/.lima/$VM_NAME/sock/docker.sock"
DOCKER_HOST_VALUE="unix://$DOCKER_SOCK"

IDLE_FILE="$HOME/.lima/$VM_NAME/.idle_since"
ACTIVE_DIR="$HOME/.lima/$VM_NAME/.active"

docker_direct() {
  (
    unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
    export DOCKER_HOST="$DOCKER_HOST_VALUE"
    "$REAL_DOCKER" "$@"
  )
}

vm_running() {
  "$LIMA_BIN" list "$VM_NAME" --format '{{.Status}}' 2>/dev/null | grep -q '^Running$'
}

has_active_client() {
  [[ -d "$ACTIVE_DIR" ]] || return 1

  local f
  local pid

  for f in "$ACTIVE_DIR"/*; do
    [[ -e "$f" ]] || break

    pid="$(basename "$f")"

    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      return 0
    else
      rm -f "$f" 2>/dev/null || true
    fi
  done

  return 1
}

if [[ ! -x "$LIMA_BIN" || ! -x "$REAL_DOCKER" ]]; then
  exit 0
fi

if ! vm_running; then
  rm -f "$IDLE_FILE" 2>/dev/null || true
  exit 0
fi

if has_active_client; then
  rm -f "$IDLE_FILE" 2>/dev/null || true
  exit 0
fi

if ! docker_direct info >/dev/null 2>&1; then
  exit 0
fi

RUNNING_CONTAINERS="$(docker_direct ps -q 2>/dev/null || true)"

if [[ -n "$RUNNING_CONTAINERS" ]]; then
  rm -f "$IDLE_FILE" 2>/dev/null || true
  exit 0
fi

mkdir -p "$(dirname "$IDLE_FILE")"

NOW="$(date +%s)"

if [[ ! -f "$IDLE_FILE" ]]; then
  echo "$NOW" > "$IDLE_FILE"
  exit 0
fi

SINCE="$(cat "$IDLE_FILE" 2>/dev/null || echo "$NOW")"

if (( NOW - SINCE >= IDLE_SECONDS )); then
  "$LIMA_BIN" stop "$VM_NAME" >/dev/null 2>&1 || true
  rm -f "$IDLE_FILE" 2>/dev/null || true
fi
