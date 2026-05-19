#!/usr/bin/env bash
# ============================================================
#  Lima + Docker 真·可执行包装器 [Production Final v1.0.3]
#  场景: Mac 公司电脑 / Web 安全工程师 / 代码审计
#
#  核心原则:
#    - shell 只负责 PATH
#    - 所有 docker 行为由 ~/.local/bin/docker 接管
#    - 不使用 ~/.zshrc docker() function
#    - 不全局 export DOCKER_HOST
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"

VM_NAME="${LIMA_DOCKER_VM_NAME:-docker}"
INSTALL_DIR="$HOME/.local/bin"
WRAPPER="$INSTALL_DIR/docker"
IDLE_SCRIPT="$INSTALL_DIR/lima-docker-idle-shutdown"

CONFIG_DIR="$HOME/.config/lima-docker-wrapper"
RUNTIME_CONF="$CONFIG_DIR/config.env"

LIMA_CFG="$HOME/.lima-docker.yaml"
INFO_FILE="$HOME/.lima-docker.info"
SANDBOX_DIR="$HOME/audit-sandbox"

# 可通过环境变量覆盖的超时配置
SOCKET_WAIT_TIMEOUT="${LIMA_DOCKER_TIMEOUT:-300}"
XCODE_CLT_TIMEOUT="${LIMA_DOCKER_XCODE_TIMEOUT:-600}"

# 自动从 host 继承代理配置（注入 VM）
HOST_HTTP_PROXY="${HTTP_PROXY:-${http_proxy:-}}"
HOST_HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-}}"
HOST_NO_PROXY="${NO_PROXY:-${no_proxy:-localhost,127.0.0.1,::1}}"

CURRENT_STEP="init"

_on_error() {
  local exit_code=$?
  local line_no=$1

  echo
  echo "════════════════════════════════════════════════════════════"
  echo "❌ 安装在 [${CURRENT_STEP}] 中断 (line ${line_no}, exit=${exit_code})"
  echo "════════════════════════════════════════════════════════════"
  echo
  echo "常见原因："
  echo "  1. 网络受限：公司防火墙阻止 cloud-images.ubuntu.com 或 get.docker.com"
  echo "     → 设置代理后重试: export HTTPS_PROXY=http://proxy:port"
  echo "  2. 磁盘空间不足：检查 df -h $HOME"
  echo "  3. Homebrew 安装失败：手动重试 brew install lima docker"
  echo "  4. Lima VM 损坏：./uninstall.sh 后重新 ./install.sh"
  echo
  echo "如需查看 VM 状态: limactl list"
  echo "如需诊断 Docker daemon: limactl shell ${VM_NAME} -- sudo systemctl status docker"
  echo
  exit "$exit_code"
}

trap '_on_error $LINENO' ERR

echo "============================================================"
echo " Lima + Docker Production Final v1.0.3"
echo " VM 名称: $VM_NAME"
echo "============================================================"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "❌ 当前脚本仅支持 macOS。"
  exit 1
fi

for f in "$LIB_DIR/wrapper.sh" "$LIB_DIR/idle-shutdown.sh"; do
  if [[ ! -f "$f" ]]; then
    echo "❌ 找不到必需的资源文件: $f"
    echo "   请确保项目结构完整，从 git 克隆或下载完整目录。"
    exit 1
  fi
done

# ============================================================
# 预检 [P1] macOS 版本
# ============================================================

CURRENT_STEP="预检-macOS版本"

_mac_ver="$(sw_vers -productVersion)"
_mac_major="$(echo "$_mac_ver" | awk -F. '{print $1+0}')"
_mac_minor="$(echo "$_mac_ver" | awk -F. '{print $2+0}')"

if (( _mac_major < 13 || (_mac_major == 13 && _mac_minor < 5) )); then
  echo "❌ macOS ${_mac_ver} 过旧（需要 13.5+）。"
  echo
  echo "   原因：Apple Virtualization.framework + Rosetta 在 13.5 之前不稳定。"
  echo "   请先升级 macOS：System Settings → General → Software Update"
  exit 1
fi

echo "✅ 预检 macOS: ${_mac_ver}"

# ============================================================
# 预检 [P2] Xcode Command Line Tools (Homebrew 依赖)
# ============================================================

CURRENT_STEP="预检-Xcode CLT"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "🔧 未检测到 Xcode Command Line Tools，正在触发安装..."
  echo "   （macOS 会弹出 GUI 对话框，请点击「安装」并等待完成）"

  xcode-select --install >/dev/null 2>&1 || true

  _waited=0
  while ! xcode-select -p >/dev/null 2>&1; do
    sleep 5
    _waited=$((_waited + 5))

    if (( _waited >= XCODE_CLT_TIMEOUT )); then
      echo
      echo "❌ Xcode CLT 安装等待超时 (${XCODE_CLT_TIMEOUT}s)。"
      echo "   请手动完成 Xcode CLT 安装后重新运行 ./install.sh"
      exit 1
    fi

    if (( _waited % 30 == 0 )); then
      echo "   ⏳ 等待 Xcode CLT 安装完成... (${_waited}s)"
    fi
  done

  echo "   ✅ Xcode CLT 已安装"
else
  echo "✅ 预检 Xcode CLT: $(xcode-select -p)"
fi

# ============================================================
# 预检 [P3] Homebrew (自动安装)
# ============================================================

CURRENT_STEP="预检-Homebrew"

if ! command -v brew >/dev/null 2>&1; then
  echo "🔧 未检测到 Homebrew，正在自动安装..."
  echo "   （Homebrew 安装过程会要求输入 macOS 登录密码——这是必需的）"
  echo

  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

  # 自动配置当前 shell 的 brew 环境
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi

  if ! command -v brew >/dev/null 2>&1; then
    echo "❌ Homebrew 安装后仍找不到 brew 命令。"
    echo "   请关闭终端重新打开，再运行 ./install.sh"
    exit 1
  fi

  echo "   ✅ Homebrew 已安装: $(brew --prefix)"
else
  echo "✅ 预检 Homebrew: $(brew --prefix)"
fi

# ============================================================
# 预检 [P4] 代理检测（自动注入到 VM）
# ============================================================

CURRENT_STEP="预检-代理"

if [[ -n "$HOST_HTTPS_PROXY" || -n "$HOST_HTTP_PROXY" ]]; then
  echo "🌐 检测到 HTTP 代理，将自动注入 VM 及 dockerd："
  [[ -n "$HOST_HTTP_PROXY"  ]] && echo "   HTTP_PROXY  = $HOST_HTTP_PROXY"
  [[ -n "$HOST_HTTPS_PROXY" ]] && echo "   HTTPS_PROXY = $HOST_HTTPS_PROXY"
  echo "   NO_PROXY    = $HOST_NO_PROXY"
else
  echo "ℹ️ 未检测到代理。若公司网络受限，可在重跑前设置："
  echo "   export HTTPS_PROXY=http://proxy.example.com:port"
fi

# ============================================================
# [0/10] 检测硬件并动态分配资源
# ============================================================

CURRENT_STEP="[0/10] 硬件检测"

echo "🔍 [0/10] 检测硬件配置..."

TOTAL_MEM_BYTES="$(sysctl -n hw.memsize)"
TOTAL_MEM_GB="$((TOTAL_MEM_BYTES / 1024 / 1024 / 1024))"

TOTAL_CPU="$(sysctl -n hw.logicalcpu 2>/dev/null || sysctl -n hw.ncpu)"
PHYSICAL_CPU="$(sysctl -n hw.physicalcpu 2>/dev/null || echo "$TOTAL_CPU")"

FREE_DISK_GB="$(df -g "$HOME" | awk 'NR==2 {print $4+0}')"

ARCH="$(uname -m)"
CHIP_INFO="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple Silicon / Unknown")"

MAC_VERSION="$(sw_vers -productVersion)"
MAC_MAJOR="$(echo "$MAC_VERSION" | awk -F. '{print $1+0}')"
MAC_MINOR="$(echo "$MAC_VERSION" | awk -F. '{print $2+0}')"

if (( TOTAL_MEM_GB <= 8 )); then
  VM_MEM=3
  CPU_RATIO=50
  TARGET_DISK=40
elif (( TOTAL_MEM_GB <= 16 )); then
  VM_MEM=6
  CPU_RATIO=50
  TARGET_DISK=60
elif (( TOTAL_MEM_GB <= 24 )); then
  VM_MEM=8
  CPU_RATIO=60
  TARGET_DISK=80
elif (( TOTAL_MEM_GB <= 32 )); then
  VM_MEM=10
  CPU_RATIO=60
  TARGET_DISK=100
elif (( TOTAL_MEM_GB <= 48 )); then
  VM_MEM=14
  CPU_RATIO=70
  TARGET_DISK=120
else
  VM_MEM=20
  CPU_RATIO=75
  TARGET_DISK=150
fi

VM_CPU="$((TOTAL_CPU * CPU_RATIO / 100))"

if (( VM_CPU < 2 )); then
  VM_CPU=2
fi

if (( PHYSICAL_CPU >= 2 && VM_CPU > PHYSICAL_CPU )); then
  VM_CPU="$PHYSICAL_CPU"
fi

if (( TOTAL_CPU < 2 )); then
  VM_CPU=1
fi

if (( FREE_DISK_GB < 40 )); then
  echo "❌ 磁盘空间不足。当前 Home 分区剩余 ${FREE_DISK_GB}GB，建议至少 40GB。"
  exit 1
fi

MAX_DISK="$((FREE_DISK_GB * 60 / 100))"
VM_DISK="$TARGET_DISK"

if (( VM_DISK > MAX_DISK )); then
  VM_DISK="$MAX_DISK"
fi

if (( VM_DISK < 30 )); then
  echo "❌ 可分配给 Lima 的磁盘空间不足。当前最多可分配 ${MAX_DISK}GB。"
  exit 1
fi

if (( TOTAL_MEM_GB <= 8 )); then
  IDLE_MINUTES=15
elif (( TOTAL_MEM_GB <= 16 )); then
  IDLE_MINUTES=30
else
  IDLE_MINUTES=60
fi

IDLE_SECONDS="$((IDLE_MINUTES * 60))"

if (( MAC_MAJOR > 13 || (MAC_MAJOR == 13 && MAC_MINOR >= 5) )); then
  VM_TYPE="vz"
else
  VM_TYPE="qemu"
fi

ENABLE_ROSETTA="false"

if [[ "$ARCH" == "arm64" && "$VM_TYPE" == "vz" ]]; then
  ENABLE_ROSETTA="true"
fi

cat <<SUMMARY

┌──────────────────────────────────────────────────────────────┐
│  🖥️  硬件检测结果                                             │
├──────────────────────────────────────────────────────────────┤
│  芯片        : $CHIP_INFO
│  架构        : $ARCH
│  macOS       : $MAC_VERSION
│  物理核心    : $PHYSICAL_CPU
│  逻辑核心    : $TOTAL_CPU
│  总内存      : ${TOTAL_MEM_GB}GB
│  剩余磁盘    : ${FREE_DISK_GB}GB
├──────────────────────────────────────────────────────────────┤
│  📦 自动分配给 Lima Docker VM                                  │
├──────────────────────────────────────────────────────────────┤
│  VM 类型      : $VM_TYPE
│  CPU          : ${VM_CPU} 核
│  内存         : ${VM_MEM}GiB
│  磁盘         : ${VM_DISK}GiB
│  Rosetta      : ${ENABLE_ROSETTA}
│  空闲关机     : ${IDLE_MINUTES} 分钟
└──────────────────────────────────────────────────────────────┘

SUMMARY

printf "✅ 确认配置并开始安装？(y/N): "
read -r confirm

if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
  echo "已取消。"
  exit 0
fi

# ============================================================
# [1/10] 安装 Homebrew 依赖包
# ============================================================

CURRENT_STEP="[1/10] 安装 Homebrew 包"

echo "🔧 [1/10] 安装 Lima / Docker / Compose / Buildx..."

BREW_PREFIX="$(brew --prefix)"

for pkg in lima docker docker-compose docker-buildx; do
  if ! brew list "$pkg" >/dev/null 2>&1; then
    brew install "$pkg"
  fi
done

REAL_DOCKER="$BREW_PREFIX/bin/docker"
LIMA_BIN="$BREW_PREFIX/bin/limactl"

if [[ ! -x "$REAL_DOCKER" ]]; then
  echo "❌ 未找到 Homebrew Docker CLI: $REAL_DOCKER"
  echo "   请执行: brew reinstall docker"
  exit 1
fi

if [[ ! -x "$LIMA_BIN" ]]; then
  echo "❌ 未找到 limactl: $LIMA_BIN"
  echo "   请执行: brew reinstall lima"
  exit 1
fi

echo "   原生 Docker CLI : $REAL_DOCKER"
echo "   Lima CLI        : $LIMA_BIN"

mkdir -p "$HOME/.docker/cli-plugins"

link_plugin() {
  local target_name="$1"
  shift

  local candidate

  for candidate in "$@"; do
    if [[ -x "$candidate" ]]; then
      ln -sfn "$candidate" "$HOME/.docker/cli-plugins/$target_name"
      echo "   ✅ 插件 $target_name -> $candidate"
      return 0
    fi
  done

  echo "   ⚠️ 未找到插件: $target_name"
  return 0
}

link_plugin docker-compose \
  "$BREW_PREFIX/opt/docker-compose/bin/docker-compose" \
  "$BREW_PREFIX/lib/docker/cli-plugins/docker-compose" \
  "$BREW_PREFIX/bin/docker-compose"

link_plugin docker-buildx \
  "$BREW_PREFIX/opt/docker-buildx/bin/docker-buildx" \
  "$BREW_PREFIX/lib/docker/cli-plugins/docker-buildx" \
  "$BREW_PREFIX/bin/docker-buildx"

# ============================================================
# [2/10] 生成 Lima 配置
# ============================================================

CURRENT_STEP="[2/10] 生成 Lima 配置"

echo "🔧 [2/10] 生成 Lima 安全加固配置..."

mkdir -p "$SANDBOX_DIR"
mkdir -p "/tmp/lima"

{
cat <<EOF_CFG
# Lima Docker VM - Production Final v1.0.3
# 生成时间: $(date '+%Y-%m-%d %H:%M:%S')
# 宿主机: $CHIP_INFO
# macOS : $MAC_VERSION
# 资源  : CPU=${VM_CPU}, MEM=${VM_MEM}GiB, DISK=${VM_DISK}GiB

vmType: "$VM_TYPE"

EOF_CFG

if [[ "$ENABLE_ROSETTA" == "true" ]]; then
cat <<EOF_CFG
vmOpts:
  vz:
    rosetta:
      enabled: true
      binfmt: true

EOF_CFG
fi

cat <<EOF_CFG
cpus: $VM_CPU
memory: "${VM_MEM}GiB"
disk: "${VM_DISK}GiB"

images:
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img"
    arch: "aarch64"
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"
    arch: "x86_64"

mounts:
  - location: "$SANDBOX_DIR"
    writable: true
  - location: "/tmp/lima"
    writable: true

portForwards:
  - guestSocket: "/var/run/docker.sock"
    hostSocket: "{{.Dir}}/sock/docker.sock"
  - guestPortRange: [1024, 65535]
    hostPortRange: [1024, 65535]
    hostIP: "127.0.0.1"

containerd:
  system: false
  user: false

provision:
  - mode: system
    script: |
      #!/bin/bash
      set -eux -o pipefail

      export DEBIAN_FRONTEND=noninteractive
      export HTTP_PROXY="${HOST_HTTP_PROXY}"
      export HTTPS_PROXY="${HOST_HTTPS_PROXY}"
      export NO_PROXY="${HOST_NO_PROXY}"
      export http_proxy="${HOST_HTTP_PROXY}"
      export https_proxy="${HOST_HTTPS_PROXY}"
      export no_proxy="${HOST_NO_PROXY}"

      # 给 apt 配置代理（如果有）
      if [ -n "${HOST_HTTPS_PROXY}${HOST_HTTP_PROXY}" ]; then
        mkdir -p /etc/apt/apt.conf.d
        {
          [ -n "${HOST_HTTP_PROXY}" ]  && echo "Acquire::http::Proxy \"${HOST_HTTP_PROXY}\";"
          [ -n "${HOST_HTTPS_PROXY}" ] && echo "Acquire::https::Proxy \"${HOST_HTTPS_PROXY}\";"
        } > /etc/apt/apt.conf.d/99proxy
      fi

      if ! command -v docker >/dev/null 2>&1; then
        apt-get update
        apt-get install -y ca-certificates curl gnupg lsb-release
        curl -fsSL https://get.docker.com | sh
      fi

      systemctl enable docker.socket docker || true

      DEFAULT_USER="\$(id -nu 1000 2>/dev/null || true)"

      if [ -z "\$DEFAULT_USER" ] && id lima >/dev/null 2>&1; then
        DEFAULT_USER="lima"
      fi

      if [ -z "\$DEFAULT_USER" ] && [ -d /home ]; then
        DEFAULT_USER="\$(find /home -mindepth 1 -maxdepth 1 -type d -exec basename {} \\; 2>/dev/null | head -n 1 || true)"
      fi

      echo "DEFAULT_USER=\${DEFAULT_USER:-none}"

      if [ -n "\${DEFAULT_USER:-}" ] && id "\$DEFAULT_USER" >/dev/null 2>&1; then
        usermod -aG docker "\$DEFAULT_USER" || true
      fi

      mkdir -p /etc/systemd/system/docker.socket.d

      printf '%s\n' \\
        '[Socket]' \\
        'SocketMode=0666' \\
        'SocketGroup=docker' \\
        > /etc/systemd/system/docker.socket.d/override.conf

      # dockerd 代理（让 docker pull 走代理）
      if [ -n "${HOST_HTTPS_PROXY}${HOST_HTTP_PROXY}" ]; then
        mkdir -p /etc/systemd/system/docker.service.d
        {
          echo "[Service]"
          [ -n "${HOST_HTTP_PROXY}" ]  && echo "Environment=\"HTTP_PROXY=${HOST_HTTP_PROXY}\""
          [ -n "${HOST_HTTPS_PROXY}" ] && echo "Environment=\"HTTPS_PROXY=${HOST_HTTPS_PROXY}\""
          echo "Environment=\"NO_PROXY=${HOST_NO_PROXY}\""
        } > /etc/systemd/system/docker.service.d/http-proxy.conf
      fi

      systemctl daemon-reload
      systemctl stop docker || true
      systemctl restart docker.socket || true
      systemctl start docker || true

probes:
  - script: |
      #!/bin/bash
      set -eux -o pipefail

      if ! timeout 180s bash -c 'until command -v docker >/dev/null 2>&1; do sleep 3; done'; then
        echo >&2 "docker is not installed yet"
        exit 1
      fi

      if ! timeout 180s bash -c 'until sudo docker info >/dev/null 2>&1; do sleep 3; done'; then
        echo >&2 "docker daemon is not ready yet"
        exit 1
      fi
EOF_CFG
} > "$LIMA_CFG"

echo "   ✅ Lima 配置已生成: $LIMA_CFG"

# ============================================================
# [3/10] 写入运行配置
# ============================================================

CURRENT_STEP="[3/10] 写运行配置"

echo "🔧 [3/10] 写入 wrapper 运行配置..."

mkdir -p "$CONFIG_DIR"

shell_quote() {
  printf "'%s'" "$(printf "%s" "$1" | sed "s/'/'\\\\''/g")"
}

write_env() {
  local key="$1"
  local val="$2"

  printf "%s=" "$key" >> "$RUNTIME_CONF"
  shell_quote "$val" >> "$RUNTIME_CONF"
  printf "\n" >> "$RUNTIME_CONF"
}

: > "$RUNTIME_CONF"

write_env VM_NAME "$VM_NAME"
write_env REAL_DOCKER "$REAL_DOCKER"
write_env LIMA_BIN "$LIMA_BIN"
write_env LIMA_CFG "$LIMA_CFG"
write_env SANDBOX_DIR "$SANDBOX_DIR"
write_env IDLE_SECONDS "$IDLE_SECONDS"
write_env IDLE_MINUTES "$IDLE_MINUTES"

echo "   ✅ 运行配置: $RUNTIME_CONF"

# ============================================================
# [4/10] 安装 docker 可执行包装器
# ============================================================

CURRENT_STEP="[4/10] 安装 wrapper"

echo "🔧 [4/10] 安装真实 docker 可执行包装器..."

mkdir -p "$INSTALL_DIR"

if [[ -e "$WRAPPER" ]] && ! grep -q "LIMA_DOCKER_PRODUCTION_FINAL_V103" "$WRAPPER" 2>/dev/null; then
  BACKUP="${WRAPPER}.backup.$(date +%Y%m%d_%H%M%S)"
  cp "$WRAPPER" "$BACKUP"
  echo "   ⚠️ 发现已有 ${WRAPPER}，已备份到 $BACKUP"
fi

install -m 755 "$LIB_DIR/wrapper.sh" "$WRAPPER"

echo "   ✅ 包装器已安装: $WRAPPER"

# ============================================================
# [5/10] 配置 PATH，只配置 PATH，不全局配置 DOCKER_HOST
# ============================================================

CURRENT_STEP="[5/10] 配置 PATH"

echo "🔧 [5/10] 配置 PATH 优先级..."

PATH_SNIPPET='
# >>> LIMA-DOCKER-WRAPPER-PATH >>>
# 让 ~/.local/bin/docker 优先于 Homebrew docker
export PATH="$HOME/.local/bin:$PATH"
# <<< LIMA-DOCKER-WRAPPER-PATH <<<
'

update_rc() {
  local rc="$1"

  touch "$rc"

  sed -i.tmp '/# >>> LIMA-DOCKER-WRAPPER-PATH >>>/,/# <<< LIMA-DOCKER-WRAPPER-PATH <<</d' "$rc" 2>/dev/null || true
  sed -i.tmp '/# >>> LIMA-DOCKER-WRAPPER >>>/,/# <<< LIMA-DOCKER-WRAPPER <<</d' "$rc" 2>/dev/null || true
  rm -f "$rc.tmp"

  printf "%s\n" "$PATH_SNIPPET" >> "$rc"

  echo "   ✅ 已更新: $rc"
}

update_rc "$HOME/.zshrc"
update_rc "$HOME/.zprofile"
update_rc "$HOME/.bashrc"
update_rc "$HOME/.bash_profile"

GUI_PATH="$INSTALL_DIR:$BREW_PREFIX/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
launchctl setenv PATH "$GUI_PATH" 2>/dev/null || true

ENV_PLIST="$HOME/Library/LaunchAgents/com.user.lima-docker-env.plist"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$ENV_PLIST" <<EOF_ENV_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.user.lima-docker-env</string>

  <key>ProgramArguments</key>
  <array>
    <string>/bin/launchctl</string>
    <string>setenv</string>
    <string>PATH</string>
    <string>$GUI_PATH</string>
  </array>

  <key>RunAtLoad</key>
  <true/>

  <key>StandardOutPath</key>
  <string>/tmp/lima-docker-env.log</string>

  <key>StandardErrorPath</key>
  <string>/tmp/lima-docker-env.err</string>
</dict>
</plist>
EOF_ENV_PLIST

launchctl bootout "gui/$UID" "$ENV_PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$UID" "$ENV_PLIST" >/dev/null 2>&1 || launchctl load "$ENV_PLIST" >/dev/null 2>&1 || true

echo "   ✅ 已设置 shell PATH"
echo "   ✅ 已设置 GUI session PATH"

# ============================================================
# [6/10] 安装空闲自动关机脚本
# ============================================================

CURRENT_STEP="[6/10] 安装 idle 脚本"

echo "🔧 [6/10] 安装空闲自动关机脚本..."

install -m 755 "$LIB_DIR/idle-shutdown.sh" "$IDLE_SCRIPT"

echo "   ✅ 空闲关机脚本: $IDLE_SCRIPT"

# ============================================================
# [7/10] 安装 LaunchAgent
# ============================================================

CURRENT_STEP="[7/10] 安装 LaunchAgent"

echo "🔧 [7/10] 安装空闲自动关机 LaunchAgent..."

PLIST="$HOME/Library/LaunchAgents/com.user.lima-docker-idle-shutdown.plist"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$PLIST" <<EOF_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.user.lima-docker-idle-shutdown</string>

  <key>ProgramArguments</key>
  <array>
    <string>$IDLE_SCRIPT</string>
  </array>

  <key>StartInterval</key>
  <integer>300</integer>

  <key>RunAtLoad</key>
  <true/>

  <key>StandardOutPath</key>
  <string>/tmp/lima-docker-idle.log</string>

  <key>StandardErrorPath</key>
  <string>/tmp/lima-docker-idle.err</string>
</dict>
</plist>
EOF_PLIST

launchctl bootout "gui/$UID" "$PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$UID" "$PLIST" >/dev/null 2>&1 || launchctl load "$PLIST" >/dev/null 2>&1 || true

echo "   ✅ LaunchAgent 已安装: $PLIST"

# ============================================================
# [8/10] 写入配置档案
# ============================================================

CURRENT_STEP="[8/10] 写配置档案"

echo "🔧 [8/10] 生成配置档案..."

cat > "$INFO_FILE" <<EOF_INFO
# Lima Docker 配置档案
# 生成时间: $(date '+%Y-%m-%d %H:%M:%S')

VM_NAME="$VM_NAME"
WRAPPER="$WRAPPER"
REAL_DOCKER="$REAL_DOCKER"
LIMA_BIN="$LIMA_BIN"
LIMA_CFG="$LIMA_CFG"
RUNTIME_CONF="$RUNTIME_CONF"
SANDBOX_DIR="$SANDBOX_DIR"

HOST_CHIP="$CHIP_INFO"
HOST_ARCH="$ARCH"
HOST_MACOS="$MAC_VERSION"
HOST_CPU_TOTAL="$TOTAL_CPU"
HOST_CPU_PHYSICAL="$PHYSICAL_CPU"
HOST_MEM_GB="$TOTAL_MEM_GB"
HOST_FREE_DISK_GB="$FREE_DISK_GB"

VM_TYPE="$VM_TYPE"
VM_CPU="$VM_CPU"
VM_MEM_GB="$VM_MEM"
VM_DISK_GB="$VM_DISK"
ROSETTA="$ENABLE_ROSETTA"

IDLE_MINUTES="$IDLE_MINUTES"
IDLE_SECONDS="$IDLE_SECONDS"
SOCKET_MODE="0666"
WRAPPER_VERSION="v1.0.3"
EOF_INFO

echo "   ✅ 配置档案: $INFO_FILE"

# ============================================================
# [9/10] 初始化 / 启动 VM，并热修复（仅对已存在 VM）
# ============================================================

CURRENT_STEP="[9/10] 启动 VM"

echo "🔧 [9/10] 初始化 / 启动 Docker VM..."
echo "   第一次会下载 Ubuntu 镜像并安装 Docker，可能需要 3-8 分钟。"

export PATH="$INSTALL_DIR:$PATH"
hash -r 2>/dev/null || true

WAS_RUNNING="false"
VM_FRESHLY_CREATED="false"

if "$LIMA_BIN" list "$VM_NAME" --format '{{.Status}}' 2>/dev/null | grep -q '^Running$'; then
  WAS_RUNNING="true"
fi

if ! "$LIMA_BIN" list --format '{{.Name}}' 2>/dev/null | grep -Fxq "$VM_NAME"; then
  echo "   VM 不存在，正在创建（含 provision，已自动注入 socket 0666 + 代理）..."
  "$LIMA_BIN" start --name="$VM_NAME" --tty=false "$LIMA_CFG"
  VM_FRESHLY_CREATED="true"
elif [[ "$WAS_RUNNING" != "true" ]]; then
  echo "   VM 已存在但未运行，正在启动..."
  "$LIMA_BIN" start "$VM_NAME"
else
  echo "   VM 已运行。"
fi

# 新建 VM 已经在 provision 阶段配置好，跳过热修复；存量 VM 才需要 hotfix。
if [[ "$VM_FRESHLY_CREATED" != "true" ]]; then
  echo "🔧 检测到存量 VM，正在热修复 socket 权限及代理配置..."

  "$LIMA_BIN" shell --workdir / "$VM_NAME" -- \
    sudo \
    "HOST_HTTP_PROXY=${HOST_HTTP_PROXY}" \
    "HOST_HTTPS_PROXY=${HOST_HTTPS_PROXY}" \
    "HOST_NO_PROXY=${HOST_NO_PROXY}" \
    bash -lc '
set -eu -o pipefail

export DEBIAN_FRONTEND=noninteractive

# 注入 apt 代理
if [ -n "${HOST_HTTPS_PROXY:-}${HOST_HTTP_PROXY:-}" ]; then
  mkdir -p /etc/apt/apt.conf.d
  : > /etc/apt/apt.conf.d/99proxy
  [ -n "${HOST_HTTP_PROXY:-}" ]  && echo "Acquire::http::Proxy \"${HOST_HTTP_PROXY}\";"  >> /etc/apt/apt.conf.d/99proxy
  [ -n "${HOST_HTTPS_PROXY:-}" ] && echo "Acquire::https::Proxy \"${HOST_HTTPS_PROXY}\";" >> /etc/apt/apt.conf.d/99proxy
fi

# 安装 docker（如果缺）
if ! command -v docker >/dev/null 2>&1; then
  HTTP_PROXY="${HOST_HTTP_PROXY:-}" HTTPS_PROXY="${HOST_HTTPS_PROXY:-}" NO_PROXY="${HOST_NO_PROXY:-}" \
    apt-get update
  HTTP_PROXY="${HOST_HTTP_PROXY:-}" HTTPS_PROXY="${HOST_HTTPS_PROXY:-}" NO_PROXY="${HOST_NO_PROXY:-}" \
    apt-get install -y ca-certificates curl gnupg lsb-release
  HTTP_PROXY="${HOST_HTTP_PROXY:-}" HTTPS_PROXY="${HOST_HTTPS_PROXY:-}" NO_PROXY="${HOST_NO_PROXY:-}" \
    bash -c "curl -fsSL https://get.docker.com | sh"
fi

systemctl enable docker.socket docker || true

DEFAULT_USER="$(id -nu 1000 2>/dev/null || true)"
[ -z "$DEFAULT_USER" ] && id lima >/dev/null 2>&1 && DEFAULT_USER="lima"
[ -z "$DEFAULT_USER" ] && [ -d /home ] && \
  DEFAULT_USER="$(find /home -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | head -n 1 || true)"

if [ -n "${DEFAULT_USER:-}" ] && id "$DEFAULT_USER" >/dev/null 2>&1; then
  usermod -aG docker "$DEFAULT_USER" || true
fi

# socket 0666 override
mkdir -p /etc/systemd/system/docker.socket.d
printf "%s\n" "[Socket]" "SocketMode=0666" "SocketGroup=docker" \
  > /etc/systemd/system/docker.socket.d/override.conf

# dockerd 代理
if [ -n "${HOST_HTTPS_PROXY:-}${HOST_HTTP_PROXY:-}" ]; then
  mkdir -p /etc/systemd/system/docker.service.d
  {
    echo "[Service]"
    [ -n "${HOST_HTTP_PROXY:-}" ]  && echo "Environment=\"HTTP_PROXY=${HOST_HTTP_PROXY}\""
    [ -n "${HOST_HTTPS_PROXY:-}" ] && echo "Environment=\"HTTPS_PROXY=${HOST_HTTPS_PROXY}\""
    echo "Environment=\"NO_PROXY=${HOST_NO_PROXY:-localhost,127.0.0.1,::1}\""
  } > /etc/systemd/system/docker.service.d/http-proxy.conf
else
  rm -f /etc/systemd/system/docker.service.d/http-proxy.conf 2>/dev/null || true
fi

systemctl daemon-reload
systemctl stop docker || true
systemctl restart docker.socket || true
systemctl start docker || true

ls -la /var/run/docker.sock
sudo docker info >/dev/null
echo "guest docker OK"
'
else
  echo "   ✅ 新建 VM 已通过 provision 配置完成，跳过热修复。"
fi

# ============================================================
# [10/10] 验证 host 侧 Docker socket / wrapper
# ============================================================

CURRENT_STEP="[10/10] 端到端自检"

echo "🔧 [10/10] 端到端自检..."

DOCKER_SOCK="$HOME/.lima/$VM_NAME/sock/docker.sock"
DOCKER_HOST_VALUE="unix://$DOCKER_SOCK"

host_docker() {
  (
    unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
    export DOCKER_HOST="$DOCKER_HOST_VALUE"
    "$REAL_DOCKER" "$@"
  )
}

ok="false"

for ((i=1; i<=SOCKET_WAIT_TIMEOUT; i++)); do
  if host_docker info >/dev/null 2>&1; then
    ok="true"
    break
  fi

  if (( i % 15 == 0 )); then
    echo "   等待 host socket... ${i}s / ${SOCKET_WAIT_TIMEOUT}s"
  fi

  sleep 1
done

if [[ "$ok" != "true" ]]; then
  echo "❌ host 侧 Docker socket 在 ${SOCKET_WAIT_TIMEOUT}s 内未就绪，输出诊断："

  echo
  echo "== limactl list =="
  "$LIMA_BIN" list "$VM_NAME" || true

  echo
  echo "== host socket =="
  ls -la "$DOCKER_SOCK" || true

  echo
  echo "== guest socket =="
  "$LIMA_BIN" shell --workdir / "$VM_NAME" -- ls -la /var/run/docker.sock || true

  echo
  echo "== override =="
  "$LIMA_BIN" shell --workdir / "$VM_NAME" -- sudo cat /etc/systemd/system/docker.socket.d/override.conf || true

  echo
  echo "== docker status =="
  "$LIMA_BIN" shell --workdir / "$VM_NAME" -- sudo systemctl status docker docker.socket --no-pager -l || true

  echo
  echo "== guest docker info =="
  "$LIMA_BIN" shell --workdir / "$VM_NAME" -- sudo docker info || true

  echo
  echo "可设置环境变量延长等待时间后重试: LIMA_DOCKER_TIMEOUT=600 ./install.sh"

  exit 1
fi

echo "   ✅ host socket OK (${i}s)"

# GUI session PATH 自检（影响 Cursor / VS Code 是否能找到 docker）
GUI_PATH_NOW="$(launchctl getenv PATH 2>/dev/null || true)"
GUI_PATH_OK="false"

case ":${GUI_PATH_NOW}:" in
  *":${INSTALL_DIR}:"*) GUI_PATH_OK="true" ;;
esac

if [[ "$GUI_PATH_OK" == "true" ]]; then
  echo "   ✅ GUI session PATH 已包含 $INSTALL_DIR"
else
  echo "   ⚠️ GUI session PATH 未包含 $INSTALL_DIR"
  echo "      → Cursor / VS Code 等 GUI 应用可能找不到 docker"
  echo "      → 解决：重启 Mac 让 LaunchAgent 生效，或重启 IDE 后手动测试"
fi

# wrapper 自检
echo
echo "🔧 验证 wrapper..."
"$WRAPPER" vm-status || true
"$WRAPPER" version >/dev/null 2>&1 && echo "   ✅ docker version OK" || echo "   ⚠️ docker version 失败"

# 端到端：拉一个 hello-world 验证 docker pull + run 全链路
echo
echo "🔧 端到端验证 docker run --rm hello-world ..."
if "$WRAPPER" run --rm hello-world >/dev/null 2>&1; then
  echo "   ✅ hello-world 验证通过"
else
  echo "   ⚠️ hello-world 失败（可能是网络问题，VM 内可能拉不到 docker.io 镜像）"
  echo "      诊断："
  echo "        ${WRAPPER} run --rm hello-world"
  echo "      若公司网受限，请确保已设置 HTTPS_PROXY 后重跑 ./install.sh"
fi

if [[ "$WAS_RUNNING" != "true" ]]; then
  echo
  echo "   初始状态 VM 未运行，安装验证完成后关闭 VM 释放内存..."
  "$WRAPPER" vm-stop || true
fi

echo
echo "════════════════════════════════════════════════════════════"
echo "✅ Lima + Docker Production Final v1.0.3 安装完成"
echo
echo "关键路径："
echo "  包装器        : $WRAPPER"
echo "  原生 Docker   : $REAL_DOCKER"
echo "  Lima 配置     : $LIMA_CFG"
echo "  运行配置      : $RUNTIME_CONF"
echo "  配置档案      : $INFO_FILE"
echo "  审计沙箱目录  : $SANDBOX_DIR"
echo
echo "⚠️ 重要：Cursor / VS Code 等 GUI 应用必须 完全退出 (Cmd+Q) 后重新打开"
echo "        关闭窗口不够 —— 进程仍持有旧 PATH。"
echo
echo "在当前终端窗口立即生效，执行："
echo
echo "  export PATH=\"\$HOME/.local/bin:\$PATH\""
echo "  hash -r"
echo
echo "验证："
echo
echo "  which docker"
echo "  docker vm-status"
echo "  docker run --rm hello-world"
echo "  docker compose version"
echo "  docker buildx version"
echo
echo "期望 which docker 输出："
echo
echo "  $WRAPPER"
echo
echo "常用命令："
echo
echo "  docker ps                     # 自动启动 VM"
echo "  docker images                 # 查看镜像"
echo "  docker run ...                # 自动启动 VM 并执行"
echo "  docker compose up -d          # 自动启动 VM 并执行 compose"
echo "  docker stop <container>       # 原生语义，停止容器"
echo "  docker stop                   # 裸命令，关闭整个 VM"
echo "  docker start                  # 启动 VM"
echo "  docker restart                # 重启 VM"
echo
echo "VM 管理："
echo
echo "  docker vm-status              # 查看状态"
echo "  docker vm-info                # 查看 VM / 容器 / 磁盘"
echo "  docker vm-shell               # 进入 Linux VM"
echo "  docker vm-stop                # 关闭 VM"
echo "  docker vm-delete              # 删除 VM，修改资源后重建"
echo
echo "审计沙箱："
echo
echo "  cd $SANDBOX_DIR"
echo "  docker audit-sandbox"
echo "  docker audit-sandbox python:3.12 bash"
echo "  docker audit-sandbox node:22 bash"
echo
echo "安全说明："
echo "  - 不使用 ~/.zshrc docker() function"
echo "  - 不全局 export DOCKER_HOST"
echo "  - shell 只负责 PATH"
echo "  - 所有 Docker 行为由 ~/.local/bin/docker 接管"
echo "  - wrapper 内部清理 DOCKER_CONTEXT 并注入 DOCKER_HOST"
echo "  - 默认仅挂载 $SANDBOX_DIR 和 /tmp/lima"
echo "  - 容器端口仅绑定 127.0.0.1"
echo "  - Docker socket 在专用 Lima VM 内使用 0666，保证 host 侧稳定访问"
echo "  - ${IDLE_MINUTES} 分钟无容器且无活跃 docker 命令后自动关机"
echo
echo "注意："
echo "  - 开源组件不等于自动满足公司安全策略，请按公司 IT 要求使用。"
echo "  - 如果旧 VM 已存在，资源配置不会自动改变；需要 docker vm-delete 后重建。"
echo "════════════════════════════════════════════════════════════"
