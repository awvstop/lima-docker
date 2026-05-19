# Lima Docker Wrapper

> 基于 Lima VM 的真·可执行 Docker 包装器 - macOS 上 Docker Desktop / OrbStack 的开源替代方案。

[![macOS](https://img.shields.io/badge/macOS-13.5+-blue.svg)](https://www.apple.com/macos/)
[![Lima](https://img.shields.io/badge/Lima-v1.0+-green.svg)](https://lima-vm.io/)
[![Version](https://img.shields.io/badge/Version-v1.0.3-success.svg)]()
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

---

## 特性

- **真·可执行包装器** (`~/.local/bin/docker`)，不是 shell function
- **零驻留内存**，不用时 0 MB 占用
- **懒启动**，敲 `docker` 自动唤醒 VM (5-8 秒)
- **空闲自关机**，无活跃命令 15-60 分钟后自动释放内存
- **硬件自适应**，按 Mac 配置自动分配 CPU / 内存 / 磁盘
- **全场景生效**：Terminal / Cursor / VS Code / bash / zsh / Makefile / npm scripts
- **100% 开源** (Homebrew lima + docker)，企业 IT 合规

---

## 对比

| | Docker Desktop | OrbStack | **本方案** |
|---|:---:|:---:|:---:|
| 商业授权 | 公司需付费 | 商业付费 | **免费** |
| 空闲内存 | 2-4 GB | 200-500 MB | **0 MB** |
| 硬件自适应 | ❌ | ❌ | ✅ |
| 空闲自关机 | ❌ | 部分 | ✅ |
| 端口默认绑定 | 0.0.0.0 | 0.0.0.0 | **127.0.0.1** |
| 企业合规 | ⚠️ | ⚠️ | ✅ |

---

## 安装

### 前置要求

- **macOS 13.5+**（脚本会检测并拒绝过旧版本）
- 至少 40 GB 可用磁盘空间
- 一个 Apple ID 登录的 Mac 账户（用于安装 Xcode CLT / Homebrew，会一次性 prompt 密码）

> Xcode Command Line Tools / Homebrew / Lima / Docker CLI 等**全部由脚本自动安装**，无需提前准备。

### 一键安装

```bash
./install.sh
```

安装流程（全自动）：
1. 检测 macOS 版本
2. 自动安装 Xcode CLT（如缺，会弹 GUI 对话框点同意）
3. 自动安装 Homebrew（如缺，需输入 sudo 密码）
4. 检测 `HTTPS_PROXY` / `HTTP_PROXY` 并**自动注入 VM + dockerd**（公司网友好）
5. 自动检测硬件，提示资源分配，输入 `y` 确认
6. 安装 Lima / Docker / Compose / Buildx
7. 创建 Lima VM 并下载 Ubuntu 镜像（3-8 分钟）
8. 配置 socket 0666 + PATH + LaunchAgent
9. **端到端自检**：`docker run --rm hello-world` 自动验证

### 环境变量（可选）

```bash
# 公司网代理（会自动注入 VM）
HTTPS_PROXY=http://proxy.company.com:8080 ./install.sh

# 慢网延长 socket 等待（默认 300s）
LIMA_DOCKER_TIMEOUT=600 ./install.sh

# 自定义 VM 名称
LIMA_DOCKER_VM_NAME=mydocker ./install.sh
```

### 激活

```bash
export PATH="$HOME/.local/bin:$PATH"
hash -r
```

新开终端窗口自动生效。

### 验证

```bash
which docker            # → ~/.local/bin/docker
docker run --rm hello-world
docker compose version
```

---

## 硬件自适应

| 总内存 | VM 内存 | CPU | 磁盘 | 空闲关机 |
|:---:|:---:|:---:|:---:|:---:|
| ≤ 8 GB | 3 GB | 50% | 40 GB | 15 min |
| ≤ 16 GB | 6 GB | 50% | 60 GB | 30 min |
| ≤ 24 GB | 8 GB | 60% | 80 GB | 60 min |
| ≤ 32 GB | 10 GB | 60% | 100 GB | 60 min |
| ≤ 48 GB | 14 GB | 70% | 120 GB | 60 min |
| > 48 GB | 20 GB | 75% | 150 GB | 60 min |

---

## 架构

```
Terminal / IDE / Script
        ↓
~/.local/bin/docker          (真实包装器, PATH 优先)
        ↓
检查 VM → 自动唤醒 → 注入 DOCKER_HOST
        ↓
/opt/homebrew/bin/docker     (原生 CLI)
        ↓
Lima VM (Ubuntu 24.04 + Docker CE)
```

**核心原则**：shell 只负责 PATH，所有 Docker 行为由 wrapper 接管。

---

## 命令参考

### 原生 Docker（自动唤醒 VM）

```bash
docker ps / images / run / build / logs / exec
docker compose up -d
docker buildx build --platform linux/amd64,linux/arm64 .
```

### VM 生命周期

```bash
docker start              # 启动 VM
docker stop               # 关闭 VM 释放内存
docker restart            # 重启 VM
docker stop <container>   # 正常停止容器（原生语义）
```

### VM 管理

```bash
docker vm-status          # 查看状态
docker vm-info            # VM + 容器 + 磁盘统计
docker vm-shell           # 进入 VM Linux 终端
docker vm-delete          # 销毁 VM（修改资源后重建）
```

### 安全沙箱

```bash
cd ~/audit-sandbox
git clone <target-repo> && cd <target-repo>

docker audit-sandbox                       # alpine + sh
docker audit-sandbox python:3.12 bash
docker audit-sandbox node:22 bash
```

特性：源码只读挂载 `/src:ro` + `cap-drop=ALL` + `no-new-privileges` + 路径白名单。

---

## 安全模型

| 维度 | 策略 |
|---|---|
| **网络** | 容器端口仅绑定 `127.0.0.1` |
| **挂载** | 仅 `~/audit-sandbox` 和 `/tmp/lima`，不挂载 Home |
| **沙箱** | 路径白名单 + capability drop + 禁止提权 |
| **环境** | 不全局 export `DOCKER_HOST`，子进程隔离注入 |
| **隔离** | Lima VM (VZ 虚拟化) 作为安全边界 |

> **注**：VM 内 socket 使用 `0666` 是为保证 macOS host 通过 Lima forwarder 稳定访问。**仅适用于专用本地 VM，不建议用于共享服务器。**

---

## 文件布局

```
~/.local/bin/
├── docker                          # 包装器主程序
└── lima-docker-idle-shutdown       # 空闲关机守护

~/.config/lima-docker-wrapper/
└── config.env                      # 运行时配置

~/Library/LaunchAgents/
├── com.user.lima-docker-env.plist
└── com.user.lima-docker-idle-shutdown.plist

~/.lima-docker.yaml                 # Lima VM 配置
~/.lima-docker.info                 # 硬件分配档案
~/audit-sandbox/                    # 代审工作目录
```

---

## 故障排查

### `docker vm-status` 报 `unknown command`

PATH 未生效，wrapper 未被命中：

```bash
export PATH="$HOME/.local/bin:$PATH"
hash -r
which docker   # 应输出 ~/.local/bin/docker
```

### Docker daemon 等待超时

```bash
docker vm-status                                          # 检查 VM
limactl shell docker -- sudo systemctl status docker     # 检查 daemon
limactl shell docker -- ls -la /var/run/docker.sock      # 检查 socket
```

期望 socket 权限：`srw-rw-rw- root docker`

### 修改 VM 资源

```bash
docker vm-delete
bash install.sh
```

### 完全重置

```bash
bash uninstall.sh
bash install.sh
```

---

## 卸载

```bash
bash uninstall.sh
```

**默认删除**：VM、wrapper、LaunchAgents、PATH 注入、Lima 配置  
**保留**：Homebrew 包、`~/audit-sandbox`、用户自有 Docker 插件

可选彻底清理：

```bash
brew uninstall lima docker docker-compose docker-buildx
rm -rf ~/audit-sandbox ~/.lima/docker ~/.docker
```

---

## 项目文件

```
.
├── README.md               # 本文档
├── LICENSE                 # MIT
├── install.sh              # 安装入口
├── uninstall.sh            # 卸载入口
└── lib/
    ├── wrapper.sh          # 装到 ~/.local/bin/docker
    └── idle-shutdown.sh    # 装到 ~/.local/bin/lima-docker-idle-shutdown
```

---

## 注意事项

- 本方案使用开源组件，但是否符合公司策略仍取决于公司 IT / 安全要求
- 不建议在共享服务器上使用 `SocketMode=0666`
- 审计不可信项目时优先使用 `~/audit-sandbox`
- 不要将 `~`、`~/.ssh`、`~/.aws` 等敏感目录挂载进容器
- Docker socket 等价于高权限入口，请谨慎运行不可信 `docker-compose.yml`

---

## License

MIT