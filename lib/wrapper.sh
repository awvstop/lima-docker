#!/usr/bin/env bash
# LIMA_DOCKER_PRODUCTION_FINAL_V103

set -euo pipefail

CONFIG_FILE="${LIMA_DOCKER_WRAPPER_CONFIG:-$HOME/.config/lima-docker-wrapper/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "❌ 找不到 Lima Docker wrapper 配置文件: $CONFIG_FILE" >&2
  echo "   请重新运行 install.sh" >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

VM_NAME="${LIMA_DOCKER_VM_NAME:-${VM_NAME:-docker}}"
LIMA_CFG="${LIMA_DOCKER_CONFIG:-${LIMA_CFG:-$HOME/.lima-docker.yaml}}"
SANDBOX_DIR="${SANDBOX_DIR:-$HOME/audit-sandbox}"

DOCKER_SOCK="$HOME/.lima/$VM_NAME/sock/docker.sock"
DOCKER_HOST_VALUE="unix://$DOCKER_SOCK"

ACTIVE_DIR="$HOME/.lima/$VM_NAME/.active"
LAST_ACTIVITY="$HOME/.lima/$VM_NAME/.last_activity"

_docker_direct() {
  (
    unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
    export DOCKER_HOST="$DOCKER_HOST_VALUE"
    "$REAL_DOCKER" "$@"
  )
}

_exists() {
  "$LIMA_BIN" list --format '{{.Name}}' 2>/dev/null | grep -Fxq "$VM_NAME"
}

_status() {
  "$LIMA_BIN" list "$VM_NAME" --format '{{.Status}}' 2>/dev/null || true
}

_running() {
  [[ "$(_status)" == "Running" ]]
}

_wait_docker() {
  local retry=0

  # 静默快路径：Docker daemon 已就绪时直接返回，不刷屏。
  if [[ -S "$DOCKER_SOCK" ]] && _docker_direct info >/dev/null 2>&1; then
    return 0
  fi

  echo "⏳ 等待 Docker daemon 就绪..." >&2

  while [[ "$retry" -lt 180 ]]; do
    if [[ -S "$DOCKER_SOCK" ]] && _docker_direct info >/dev/null 2>&1; then
      echo "✅ Docker 已就绪。" >&2
      return 0
    fi

    sleep 1
    retry=$((retry + 1))
  done

  echo "❌ Docker daemon 等待超时。" >&2
  echo "   可尝试: docker vm-status" >&2
  echo "   或执行: docker vm-shell" >&2
  exit 1
}

_start_vm() {
  if [[ ! -x "$REAL_DOCKER" ]]; then
    echo "❌ 原生 Docker CLI 不存在: $REAL_DOCKER" >&2
    exit 127
  fi

  if [[ ! -x "$LIMA_BIN" ]]; then
    echo "❌ limactl 不存在: $LIMA_BIN" >&2
    exit 127
  fi

  if ! _exists; then
    echo "🧱 Lima Docker VM 不存在，正在创建: $VM_NAME" >&2
    echo "   配置文件: $LIMA_CFG" >&2
    "$LIMA_BIN" start --name="$VM_NAME" --tty=false "$LIMA_CFG"
  elif ! _running; then
    echo "⚠️ Docker VM 未运行，正在自动启动..." >&2
    "$LIMA_BIN" start "$VM_NAME" >/dev/null
  fi

  _wait_docker
}

_stop_vm() {
  if ! _exists; then
    echo "ℹ️ Docker VM 尚未创建，无需关闭。"
    exit 0
  fi

  if _running; then
    echo "💤 正在关闭 Docker VM 并释放内存..."
    "$LIMA_BIN" stop "$VM_NAME"
    echo "✅ Docker VM 已关闭。"
  else
    echo "ℹ️ Docker VM 当前未运行。"
  fi
}

_restart_vm() {
  if _exists; then
    echo "🔄 正在重启 Docker VM..."
    "$LIMA_BIN" stop "$VM_NAME" >/dev/null 2>&1 || true
    "$LIMA_BIN" start "$VM_NAME"
  else
    echo "🧱 Docker VM 不存在，正在创建..."
    "$LIMA_BIN" start --name="$VM_NAME" --tty=false "$LIMA_CFG"
  fi

  _wait_docker
}

_status_vm() {
  if ! _exists; then
    echo "Docker VM: not created"
    exit 0
  fi

  echo "== Lima VM =="
  "$LIMA_BIN" list "$VM_NAME"

  if _running; then
    echo
    echo "== Docker Version =="
    _docker_direct version || true

    echo
    echo "== Running Containers =="
    _docker_direct ps || true

    echo
    echo "== Docker Disk Usage =="
    _docker_direct system df || true
  fi
}

_shell_vm() {
  _start_vm
  exec "$LIMA_BIN" shell "$VM_NAME"
}

_delete_vm() {
  echo "⚠️ 即将删除 Docker VM: $VM_NAME"
  echo "   所有镜像、容器、volume 都会丢失。"
  printf "确认输入 yes 继续: "
  read -r confirm

  if [[ "$confirm" == "yes" ]]; then
    exec "$LIMA_BIN" delete -f "$VM_NAME"
  else
    echo "取消。"
    exit 0
  fi
}

_run_docker() {
  mkdir -p "$ACTIVE_DIR" "$(dirname "$LAST_ACTIVITY")"

  local marker="$ACTIVE_DIR/$$"

  {
    echo "pid=$$"
    echo "time=$(date +%s)"
    echo "cmd=docker $*"
  } > "$marker" 2>/dev/null || true

  date +%s > "$LAST_ACTIVITY" 2>/dev/null || true

  cleanup() {
    rm -f "$marker" 2>/dev/null || true
  }

  trap cleanup EXIT INT TERM

  set +e
  _docker_direct "$@"
  local rc=$?
  set -e

  cleanup
  trap - EXIT INT TERM

  return "$rc"
}

_audit_sandbox() {
  _start_vm

  local image="${1:-alpine}"

  if [[ "$#" -gt 0 ]]; then
    shift
  fi

  if [[ "$#" -eq 0 ]]; then
    set -- sh
  fi

  local pwd_real
  local sandbox_real

  pwd_real="$(pwd -P)"
  sandbox_real="$(cd "$SANDBOX_DIR" && pwd -P)"

  case "$pwd_real/" in
    "$sandbox_real"/*|"/tmp/lima/"*)
      ;;
    *)
      echo "❌ audit-sandbox 只允许在安全挂载目录内运行。" >&2
      echo "   当前目录: $pwd_real" >&2
      echo "   允许目录: $sandbox_real" >&2
      echo "   允许目录: /tmp/lima" >&2
      echo >&2
      echo "建议:" >&2
      echo "   cd $SANDBOX_DIR" >&2
      echo "   git clone <target> && cd <target>" >&2
      echo "   docker audit-sandbox python:3.12 bash" >&2
      exit 1
      ;;
  esac

  set +e
  _run_docker run --rm -it \
    --network=bridge \
    --cap-drop=ALL \
    --security-opt=no-new-privileges \
    -v "$pwd_real:/src:ro" \
    -w /src \
    "$image" "$@"
  local rc=$?
  set -e

  exit "$rc"
}

_show_help() {
  cat <<HELP
Lima Docker Wrapper commands:

  docker ps / run / build / compose ...
      原生 Docker 命令，自动启动 Lima VM。

  docker start
      启动 Docker VM。

  docker stop
      关闭 Docker VM，释放内存。

  docker restart
      重启 Docker VM。

  docker stop <container>
      原生 Docker 语义：停止容器。

  docker start <container>
      原生 Docker 语义：启动容器。

  docker vm-start
  docker vm-stop
  docker vm-restart
  docker vm-status
  docker vm-info
  docker vm-shell
  docker vm-delete

  docker audit-sandbox [image] [cmd]
      在当前目录启动只读、最小权限审计沙箱。
      当前目录必须位于:
        $SANDBOX_DIR
        /tmp/lima

HELP
}

if [[ "$#" -eq 0 ]]; then
  exec "$REAL_DOCKER"
fi

case "${1:-}" in
  -v|--version|-h|--help|help|completion|context)
    exec "$REAL_DOCKER" "$@"
    ;;
esac

case "${1:-}" in
  vm-start)
    _start_vm
    exit 0
    ;;
  vm-stop)
    _stop_vm
    exit 0
    ;;
  vm-restart)
    _restart_vm
    exit 0
    ;;
  vm-status|status)
    _status_vm
    exit 0
    ;;
  vm-info)
    _status_vm
    exit 0
    ;;
  vm-shell|shell)
    _shell_vm
    ;;
  vm-delete)
    _delete_vm
    ;;
  vm-help|vm-*)
    _show_help
    exit 0
    ;;
  audit-sandbox)
    shift
    _audit_sandbox "$@"
    ;;
esac

if [[ "$#" -eq 1 ]]; then
  case "$1" in
    start)
      _start_vm
      exit 0
      ;;
    stop)
      _stop_vm
      exit 0
      ;;
    restart)
      _restart_vm
      exit 0
      ;;
  esac
fi

_start_vm

set +e
_run_docker "$@"
rc=$?
set -e

exit "$rc"
