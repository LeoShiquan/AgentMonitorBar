# Agent MonitorBar

[English](./README_EN.md) | 简体中文

> **原生 macOS 菜单栏多 Agent 会话监控器（Swift 6 / SwiftUI），开箱即用，同时盯住 Antigravity 与 Codex 多项目并行任务。**

当你在多个项目里同时跑多个 **Codex** 和 **Antigravity** 会话时，最消耗精力的往往不是等 AI 生成，而是来回切窗口、挨个项目翻聊天记录：哪个还在跑、哪个卡在等命令审批、哪个其实早就跑完了，全得自己盯。

**Agent MonitorBar** 把所有本机主会话收进 macOS 右上角菜单栏，零第三方依赖、纯本地只读采集、双击即用：

- **正在执行一目了然**：菜单栏实时显示运行中会话数与平均进度；下拉面板展示跨项目并行任务的进度条、当前阶段、最新工具动态、工作目录与每秒更新的计时器（自动过滤子代理，不刷屏）。
- **卡审批立刻提醒**：检测到 Antigravity 或 Codex 等待人工确认 / 审批时，菜单栏图标立即切为琥珀橙并播放提示音，面板置顶「去确认」横幅。
- **刚完成自动标「未读」**：后台跑完尚未查看的会话在菜单栏亮绿提示，并在历史列表中置顶高亮标红点与红底「未读」徽章，点击查看后自动消红。
- **点一下一键直达会话**：
  - 点击 **Antigravity** 会话 → 通过 macOS 辅助功能（Accessibility API）直接唤起客户端并定位进入对应 `/c/<id>` 对话（侧栏收起时自动回退校验式 `⌘K` 搜索）。
  - 点击 **Codex** 会话 → 优先唤起本机 Codex 桌面端，或在本地 HUD 监控大屏直接展开该会话的完整对话与工具执行抽屉。
- **自带本地 HUD 监控大屏**：点击面板底部「打开监控大屏」即可在浏览器查看所有运行中会话、子代理、完整分页对话记录与执行日志。

---

## 界面预览

### 一键跨项目跳转演示

<p align="center">
  <a href="docs/images/demo-one-click-jump.mp4">
    <img src="docs/images/demo-one-click-jump.gif" width="760" alt="Agent MonitorBar 一键跨项目跳转与审批闭环演示">
  </a>
</p>

> 点击演示图可查看 60fps 原画视频（[demo-one-click-jump.mp4](docs/images/demo-one-click-jump.mp4)）。

| 执行中 + 待确认 + 刚完成未读 | 全部完成后：未读红点与最近 10 条历史 |
| :---: | :---: |
| <img src="docs/images/01-running-and-unread.png" width="380" alt="执行中与未读状态"> | <img src="docs/images/02-completed-unread.png" width="380" alt="历史对话与未读红点"> |

### macOS 菜单栏 4 种常驻状态

<p align="center">
  <img src="docs/images/03-menubar-badges.png" width="660" alt="macOS 菜单栏 4 种常驻状态">
</p>

---

## 快速安装

### 方式一：直接下载预编译包（推荐，Apple Silicon M1–M4 Mac）

不需要 `git clone`，也不需要装 Xcode 或 Swift：

1. 前往 [Releases](https://github.com/LeoShiquan/AgentMonitorBar/releases/latest) 下载 `Agent-MonitorBar-v1.0.0-macos-arm64.zip` 并解压；
2. 将 `Agent MonitorBar.app` 拖入「应用程序（`/Applications`）」文件夹；
3. 因为本开源包未做 Apple 付费公证，首次打开前在终端执行一行解除 macOS 下载隔离命令，之后直接双击启动即可：

```bash
xattr -cr "/Applications/Agent MonitorBar.app"
```

### 方式二：从源码一键编译安装（Apple Silicon & Intel Mac）

### 环境要求与兼容版本

- **macOS 13.0+**（Apple Silicon / Intel 均可）
- **Xcode Command Line Tools**（含 Swift 6 / `swiftc`）
- **Python 3.9+**（系统自带或 Homebrew 均可，**零第三方 pip 依赖**）
- **Antigravity**：已在 **Antigravity Desktop `2.41.1`**（配合 `agy` CLI `1.5.31`）验证通过；兼容使用相同本地数据库与 `/c/<id>` 路由结构的 **2.x 系列**（依赖 `~/.gemini/antigravity/conversation_summaries.db`、`conversations/*.db`、`annotations/*.pb` 与 `brain/*/transcript.jsonl`）。
- **Codex**：支持监控本机 `~/.codex/` 的桌面端与 CLI 主会话（实时进度、待确认审批、未读完成标记）；点击 Codex 会话会优先切到 Codex 桌面端前台，或在本地 HUD 监控大屏直接展开该条会话的完整对话与日志抽屉。

### 一键编译、测试并安装到 `/Applications`

```bash
git clone https://github.com/LeoShiquan/AgentMonitorBar.git
cd AgentMonitorBar
chmod +x build.sh test.sh install.sh
./install.sh
```

`install.sh` 会自动完成：
1. 编译原生 SwiftUI 应用并将零依赖 Python 采集后端与监控大屏打包进 `Agent MonitorBar.app/Contents/Resources/backend`；
2. 运行全量 Python 后端测试、多时区 Swift 单元测试与安装脚本回滚测试；
3. 校验签名与 `--self-check` 后原子安装至 `/Applications/Agent MonitorBar.app` 并启动。

仅本地编译与测试（不安装到 `/Applications`）：

```bash
./build.sh
./test.sh
```

### 首次开启一键跳转权限（可选）

如果需要点击 Antigravity 会话时自动切入具体对话页面，首次点击按提示前往：

**系统设置 → 隐私与安全性 → 辅助功能** → 勾选 **Agent MonitorBar** 即可。

---

## 架构与隐私安全

```text
Agent MonitorBar.app (Swift 6 + AppKit + SwiftUI)
 ├── 菜单栏彩色徽章 & 低功耗自适应轮询（展开 2s / 运行 5s / 待命 15s / 息屏暂停）
 ├── AntigravityNavigator (Accessibility API 直达 /c/<id> + 校验式 ⌘K 兜底)
 ├── CodexNavigator (唤起 Codex 桌面端或直达监控大屏抽屉)
 └── EmbeddedBackendManager (随 App 自动拉起 & --parent-pid 退出自动回收)
       └── backend/agent_monitor (纯 Python 标准库, 仅绑定 127.0.0.1)
             ├── 只读扫描 ~/.gemini/antigravity/ 与 ~/.codex/ 本地会话记录
             ├── 每次启动随机生成 X-Viewer-Key，强制校验 Host/Origin/CSP
             └── 内置零外链 HUD Web 监控大屏 (/monitor/)
```

- **100% 本地只读**：所有数据均留在你的本机回环地址 `127.0.0.1`，不发起任何外网请求、不上传任何对话内容或遥测数据。
- **不侵入目标软件**：只读解析本地持久化日志与数据库，不注入代理、不修改系统剪贴板。
- **子进程零残留**：内置后端随 App 启动自动拉起，绑定 `--parent-pid` 守护，退出 App 即刻清理。

---

## 高级环境变量

| 环境变量 | 说明 |
| :--- | :--- |
| `AGENT_MONITOR_ORIGIN` | 连接外部已运行的监控服务地址（仅允许 `127.0.0.1` 或 `localhost`），设置后跳过内置后端拉起 |
| `AGENT_MONITOR_PYTHON` | 显式指定用于运行内置后端的 `python3` 可执行路径 |
| `MONITORBAR_SIGN_IDENTITY` | 指定个人代码签名证书名，避免 ad-hoc 重编导致 `CDHash` 变化需重新授权辅助功能 |
| `AGENT_MONITORBAR_BUNDLE_ID` | 自定义 Bundle Identifier（默认 `io.github.agentmonitorbar.app`） |

独立运行本地监控大屏（不启动菜单栏 App）：

```bash
PYTHONPATH=backend python3 -m agent_monitor --port 18865
# 浏览器打开 http://127.0.0.1:18865/
```

---

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
