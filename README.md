# SsScripts

公开安装脚本与程序包仓库（避免私有 `relaydock` 仓库 raw/Release 404）。

## 目录

```text
relaydock/          # 安装脚本
packages/v0.1.11/   # 把预编译二进制放这里（你自行放入）
```

程序包命名示例：`relaydock-service-linux-amd64`、`relaydock-agent-linux-amd64`（以及 arm64 / `.sha256`）。

---

## 面板里一键复制（推荐）

面板升级包含本功能后：

1. **概览页**：安装 / 更新 / 卸载一键命令（面板、Agent、同机）
2. **新建节点 / 轮换令牌**：弹窗里直接复制 Agent 一键安装命令（已带齐参数）
3. 面板也会托管脚本：`https://你的面板/install/{service,agent,colocated,update-*,uninstall-*}.sh`

---

## 更新（保留 env）

```bash
# 只更新面板
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/update-service.sh | sudo bash

# 只更新 Agent（需已有 /etc/relaydock/agent.env）
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/update-agent.sh | sudo bash

# 同机：面板 + Agent
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/update-colocated.sh | sudo bash
```

## 卸载

默认保留数据和 env；清空加 `RELAYDOCK_PURGE=1`。Agent 顺带删 sing-box 加 `RELAYDOCK_REMOVE_SINGBOX=1`。

```bash
# 卸面板
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/uninstall-service.sh | sudo env RELAYDOCK_PURGE=0 bash

# 卸 Agent
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/uninstall-agent.sh | sudo env RELAYDOCK_PURGE=0 bash

# 同机全卸
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/uninstall-colocated.sh | sudo env RELAYDOCK_PURGE=0 bash
```

## 管理菜单（推荐）

```bash
# 首次：下载并打开菜单（安装/更新/卸载/启停/日志）
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/relaydock.sh | sudo bash

# 装好后服务器上直接用
sudo relaydock
sudo relaydock status
sudo relaydock restart
sudo relaydock update
sudo relaydock uninstall
```

## 短命令（不进菜单时）

```bash
# 面板（交互：域名/IP、监听、SQLite/MySQL、管理员）
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-service.sh | sudo bash

# 预填公网地址，其余仍问答
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-service.sh \
  | sudo bash -s -- https://panel.example.com

# 节点 Agent（参数：面板地址 节点ID 令牌）
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-agent.sh \
  | sudo bash -s -- https://panel.example.com 1 'TOKEN'

# 同机 Agent（面板与 Agent 同一台，第一参数用 local）
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-agent.sh \
  | sudo bash -s -- local 1 'TOKEN'

# 更新 / 卸载
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/update-service.sh | sudo bash
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/uninstall-agent.sh | sudo bash
```

面板升级后也可用本机托管全路径，例如：`https://你的面板域名/install/agent.sh`。

自动化安装加 `RELAYDOCK_NONINTERACTIVE=1` 并预置环境变量。

---

## 同机部署（面板 + Agent 同一台 VPS）

```bash
# 1) 装面板
curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-colocated.sh \
  | sudo bash -s -- https://panel.example.com

# 2) 登录面板 → 新建节点 → 复制弹窗里的「同机」一键命令
```

同机要点：Agent 走 `http://127.0.0.1:8080`；目录分离；缺 sing-box 时会尝试自动安装。

---

## 版本

默认从 `packages/v0.1.11/` 下载：

```bash
RELAYDOCK_VERSION=v0.1.11
# 或
RELAYDOCK_PACKAGE_BASE=https://raw.githubusercontent.com/SsCat999/SsScripts/main/packages/v0.1.11
```
