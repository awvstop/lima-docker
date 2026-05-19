#!/usr/bin/env bash
# ============================================================
# Lima Docker Wrapper 卸载器
# 卸载内容:
#   - Lima docker VM
#   - ~/.local/bin/docker wrapper
#   - idle shutdown script
#   - LaunchAgents
#   - PATH 注入块
#   - Lima wrapper 配置
#
# 不默认卸载:
#   - Homebrew 包
#   - ~/audit-sandbox
#   - 用户自有 Docker CLI 插件
# ============================================================

set -euo pipefail

echo "🗑️  卸载 Lima Docker Production Final..."
echo

CFG="$HOME/.config/lima-docker-wrapper/config.env"

if [[ -f "$CFG" ]]; then
  # shellcheck disable=SC1090
  source "$CFG"
fi

BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
LIMA_BIN="${LIMA_BIN:-$BREW_PREFIX/bin/limactl}"
VM_NAME="${VM_NAME:-docker}"

printf "⚠️  即将删除 Lima Docker VM、wrapper、配置、PATH 注入、LaunchAgent。输入 yes 继续: "
read -r confirm

if [[ "$confirm" != "yes" ]]; then
  echo "已取消。"
  exit 0
fi

echo
echo "[1/6] 停止/删除 Lima VM..."

if [[ -x "$LIMA_BIN" ]]; then
  "$LIMA_BIN" stop "$VM_NAME" 2>/dev/null || true
  "$LIMA_BIN" delete -f "$VM_NAME" 2>/dev/null || true
else
  echo "   ⚠️ 未找到 limactl，跳过 VM 删除: $LIMA_BIN"
fi

echo "[2/6] 卸载 LaunchAgents..."

for label in com.user.lima-docker-idle-shutdown com.user.lima-docker-env; do
  plist="$HOME/Library/LaunchAgents/${label}.plist"

  if [[ -f "$plist" ]]; then
    launchctl bootout "gui/$UID" "$plist" 2>/dev/null || true
    launchctl unload "$plist" 2>/dev/null || true
    rm -f "$plist"
    echo "   ✅ 已删除: $plist"
  else
    launchctl bootout "gui/$UID/${label}" 2>/dev/null || true
  fi
done

echo "[3/6] 清理 shell PATH 注入..."

for rc in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile"; do
  if [[ -f "$rc" ]]; then
    cp "$rc" "$rc.bak-uninstall-$(date +%Y%m%d_%H%M%S)"
    sed -i.tmp '/# >>> LIMA-DOCKER-WRAPPER-PATH >>>/,/# <<< LIMA-DOCKER-WRAPPER-PATH <<</d' "$rc" || true
    sed -i.tmp '/# >>> LIMA-DOCKER-WRAPPER >>>/,/# <<< LIMA-DOCKER-WRAPPER <<</d' "$rc" || true
    rm -f "$rc.tmp"
    echo "   ✅ 已清理: $rc"
  fi
done

echo "[4/6] 删除 wrapper / 配置文件..."

rm -f "$HOME/.local/bin/docker"
rm -f "$HOME/.local/bin/lima-docker-idle-shutdown"
rm -f "$HOME/.lima-docker.yaml"
rm -f "$HOME/.lima-docker.info"
rm -rf "$HOME/.config/lima-docker-wrapper"

echo "   ✅ 已删除 wrapper 与配置"

echo "[5/6] 可选清理 Docker CLI 插件软链..."

for plugin in docker-compose docker-buildx; do
  p="$HOME/.docker/cli-plugins/$plugin"

  if [[ -L "$p" ]]; then
    target="$(readlink "$p" || true)"

    case "$target" in
      "$BREW_PREFIX"/*)
        rm -f "$p"
        echo "   ✅ 已删除 Homebrew 插件软链: $p -> $target"
        ;;
      *)
        echo "   ℹ️ 保留非 Homebrew 插件软链: $p -> $target"
        ;;
    esac
  elif [[ -e "$p" ]]; then
    echo "   ℹ️ 保留用户自有插件文件: $p"
  fi
done

echo "[6/6] 完成提示..."

echo
echo "✅ 卸载完成。"
echo
echo "建议重新打开 Terminal / Cursor / VS Code。"
echo
echo "如果当前 shell 仍缓存旧 docker 路径，可执行:"
echo
echo "  hash -r"
echo "  rehash"
echo
echo "如需卸载 Homebrew 包，可执行:"
echo
echo "  brew uninstall lima docker docker-compose docker-buildx"
echo
echo "如需移除审计沙箱目录:"
echo
echo "  rm -rf ~/audit-sandbox"
echo
echo "如需手动确认残留:"
echo
echo "  ls -la ~/.local/bin/docker"
echo "  ls -la ~/.lima/docker"
echo "  grep -n \"LIMA-DOCKER\" ~/.zshrc ~/.zprofile ~/.bashrc ~/.bash_profile 2>/dev/null"
