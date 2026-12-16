# Agent MonitorBar

English | [简体中文](./README.md)

> **A native macOS menu bar session monitor (Swift 6 / SwiftUI) for multi-project Antigravity & Codex workflows — zero external dependencies, local-only, ready out of the box.**

When running multiple **Codex** and **Antigravity** sessions across different projects at once, the real bottleneck isn't waiting on the model — it's hunting across windows and apps to figure out which task is still running, which one is blocked waiting for approval, and which one quietly finished ten minutes ago.

**Agent MonitorBar** brings all top-level local sessions into your macOS menu bar:

- **Live Multi-Project Visibility**: See active session count and average progress right in the menu bar; open the popover for per-session progress bars, stages, latest tool activity, project folder badges, and live timers (subagents are filtered out to avoid noise).
- **Instant Approval Alerts**: When an Antigravity or Codex session pauses for human confirmation or command approval, the menu bar turns amber with a sound cue and pins a quick **Confirm** banner at the top.
- **Unread Completion Badges**: Newly finished sessions light up green in the menu bar and show a red dot + red **Unread** pill in the history list until you open them.
- **One-Click Jump to Session**:
  - **Antigravity sessions**: Brings Antigravity to front and jumps directly to `/c/<id>` via macOS Accessibility API (with verified `⌘K` search fallback when the sidebar is collapsed).
  - **Codex sessions**: Activates the Codex desktop app when running, or opens the session's live transcript & tool drawer directly in the bundled local HUD dashboard.
- **Bundled Local HUD Dashboard**: Click **Open Monitor Wall** at the bottom of the popover to inspect all sessions, subagents, paginated messages, and execution logs in your browser.

---

## Screenshots

### One-Click Jump Demo

<p align="center">
  <a href="docs/images/demo-one-click-jump.mp4">
    <img src="docs/images/demo-one-click-jump.gif" width="760" alt="Agent MonitorBar one-click cross-project jump and approval demo">
  </a>
</p>

> Click the preview to view the full 60fps video ([demo-one-click-jump.mp4](docs/images/demo-one-click-jump.mp4)).

| Active Sessions, Approval Alert & Unread Completions | Completed History with Unread Indicators |
| :---: | :---: |
| <img src="docs/images/01-running-and-unread.png" width="380" alt="Running and unread sessions"> | <img src="docs/images/02-completed-unread.png" width="380" alt="Completed history with unread badges"> |

### Menu Bar Status States

<p align="center">
  <img src="docs/images/03-menubar-badges.png" width="660" alt="macOS menu bar states">
</p>

---

## Quick Start

### Option 1: Direct Download (Recommended for Apple Silicon M1–M4 Macs)

No `git clone`, Xcode, or Swift toolchain required:

1. Download `Agent-MonitorBar-v1.0.0-macos-arm64.zip` from [Releases](https://github.com/LeoShiquan/AgentMonitorBar/releases/latest) and unzip it.
2. Drag `Agent MonitorBar.app` into `/Applications`.
3. Because this open-source build is ad-hoc signed (not notarized with a paid Apple Developer account), clear the macOS quarantine attribute once before opening:

```bash
xattr -cr "/Applications/Agent MonitorBar.app"
```

### Option 2: Build & Install from Source (Apple Silicon & Intel Macs)

### Requirements & Compatibility

- **macOS 13.0+** (Apple Silicon or Intel)
- **Xcode Command Line Tools** (`swiftc` / Swift 6)
- **Python 3.9+** (standard library only — **zero pip dependencies**)
- **Antigravity**: Verified on **Antigravity Desktop `2.41.1`** (with `agy` CLI `1.5.31`); compatible with **2.x releases** sharing the local SQLite/protobuf schema (`~/.gemini/antigravity/conversation_summaries.db`, `conversations/*.db`, `annotations/*.pb`, and `brain/*/transcript.jsonl`) and `/c/<id>` routing.
- **Codex**: Monitors local Codex desktop and CLI sessions under `~/.codex/` (live progress, approval alerts, unread completion badges); clicking a Codex session activates the Codex desktop app when running or opens the full session drawer in the bundled local HUD dashboard.

### Build, Test & Install

```bash
git clone https://github.com/LeoShiquan/AgentMonitorBar.git
cd AgentMonitorBar
chmod +x build.sh test.sh install.sh
./install.sh
```

`install.sh` builds the native app bundle (embedding the zero-dependency Python collector and HUD dashboard inside `Contents/Resources/backend`), runs the Python + multi-timezone Swift + shell regression suites, verifies code signing and `--self-check`, and atomically installs `/Applications/Agent MonitorBar.app`.

To build and test without installing:

```bash
./build.sh
./test.sh
```

### Accessibility Permission (Optional, for Antigravity Deep Jump)

To let clicks jump directly into a specific Antigravity conversation, enable **Agent MonitorBar** under:

**System Settings → Privacy & Security → Accessibility**

---

## Privacy & Security

- **100% Local & Read-Only**: Binds strictly to `127.0.0.1` with a per-launch random `X-Viewer-Key`, strict `Host`/`Origin` checks, and strict CSP headers. Zero outbound network calls.
- **Clean Lifecycle**: The bundled backend watches the app's `--parent-pid` and shuts down automatically whenever `Agent MonitorBar.app` quits.
- **Non-Intrusive**: Never touches your clipboard or injects hooks into target apps.

---

## Environment Variables

| Variable | Description |
| :--- | :--- |
| `AGENT_MONITOR_ORIGIN` | Connect to an external local backend (`127.0.0.1` / `localhost` only) instead of launching the embedded server |
| `AGENT_MONITOR_PYTHON` | Custom `python3` executable path for the embedded backend |
| `MONITORBAR_SIGN_IDENTITY` | Custom code-signing identity to keep `CDHash` stable across rebuilds |
| `AGENT_MONITORBAR_BUNDLE_ID` | Override the default bundle identifier (`io.github.agentmonitorbar.app`) |

Run the standalone HUD dashboard without the menu bar app:

```bash
PYTHONPATH=backend python3 -m agent_monitor --port 18865
# Open http://127.0.0.1:18865/
```

---

## License

Released under the [MIT License](./LICENSE).
