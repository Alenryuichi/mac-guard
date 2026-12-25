<div align="center">
  <img src="assets/AppIconPreview.png" width="120" height="120" alt="MacGuard App Icon" />

  <h1>MacGuard</h1>

  <p>
    <strong>让 7×24 运行的 Mac 与 AI Agent 宿主机保持在线、流畅与自愈。</strong><br />
    面向 macOS 13+ 的极简、零第三方依赖原生 SwiftUI 菜单栏守护工具。
  </p>

  <p>
    <a href="https://github.com/Alenryuichi/mac-guard/actions/workflows/ci.yml"><img src="https://github.com/Alenryuichi/mac-guard/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/Alenryuichi/mac-guard/releases/latest"><img src="https://img.shields.io/github/v/release/Alenryuichi/mac-guard?label=Release&color=0969DA" alt="Latest Release" /></a>
    <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white" alt="macOS 13+" /></a>
    <a href="https://swift.org/"><img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" /></a>
    <a href="#架构与安全设计"><img src="https://img.shields.io/badge/dependencies-0-2EA043" alt="零依赖" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-0969DA" alt="MIT License" /></a>
  </p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
  </p>
</div>

<p align="center">
  <img src="assets/screenshot-hero-zh.png" width="100%" alt="MacGuard 浅色概览、深色概览与 24×7 主机就绪度界面展示" />
</p>

---

MacGuard 静默常驻在 macOS 菜单栏（`LSUIElement`，不占 Dock 栏），专为开发者主力机以及 7×24 小时运行的 Mac mini / Mac Studio / 长期插电 MacBook 设计，全部采用原生 Swift 编写，零第三方依赖包。

## 为什么做 MacGuard？

长期不关机、持续运行编译构建、Docker、多 Git Worktree 或 7×24 AI Coding Agent 的 Mac，最容易在以下三类问题上无声卡死或断连——而普通监控软件往往只能在已经卡死后「事后展示」：

- **文件事件与 Spotlight 守护风暴**：高频文件变动会让 `fseventsd`、`mds`、`mds_stores` 飙升到数 GB 内存甚至进入 `stuck` 僵死状态，直接拖死全机响应。MacGuard 每 5 分钟静默巡检，经二次复检与冷却期保护后，只自动重启确认异常的系统守护进程。
- **静默休眠与半夜自动重启**：长期插电的 Mac 可能意外进入休眠、断开远程会话，或在深夜因系统更新自动重启导致后台 Agent 停摆。MacGuard 提供免 Root 防休眠（`IOPMAssertion`）、7×24 主机就绪度体检（`pmset`、FileVault、自动更新重启），以及意外重启上线后的自动 Webhook 告警（`NOTIFY_ON_BOOT=1`）。
- **隐形磁盘爆满与 APFS 快照陷阱**：Time Machine 本地 APFS 快照与外置代码盘的 Spotlight 索引会悄悄吃掉大量 SSD 空间。MacGuard 监控系统盘与所有可写外置卷的真实剩余空间，支持一键安全瘦身快照，并逐卷开关/清理 Spotlight 索引。

## 核心能力矩阵

| 模块 | 功能说明 | 权限要求 |
| --- | --- | --- |
| **克制的顶栏状态监控** | Braun 风格 `24` 状态标与翡翠绿/橙/红健康 LED，配合等宽数字显示 `CPU%`、可选 `RAM%` 与 `↑↓` 实时网速；零宽度抖动，不占 Dock。 | 普通用户 |
| **系统、热节流、Uptime 与电池健康** | 每 2 秒基于 Mach/sysctl/IOKit 低开销采样 CPU（用户/系统拆解）、内存、Swap、连续运行时间（`kern.boottime`）、热降频预警，以及 MacBook 专属电池温度/长期满电提醒。 | 普通用户 |
| **免 Root 防休眠** | 基于原生 `IOPMAssertion` 一键切换「关 / 仅插电 / 常开」，支持允许息屏省电及低电量自动暂停（15% / 20% / 30%）。 | 普通用户 |
| **7×24 主机就绪度体检** | 独立的 **24×7 主机** 标签页自动检查插电 `pmset` 策略、FileVault 开机解锁风险、系统自动更新重启与守护状态，支持一键应用 7×24 插电防休眠策略（不动电池策略）。 | 应用时管理员授权 |
| **后台守护清理 & 异常重启通知** | 每 5 分钟静默巡检 `fseventsd`、`mds`、`mds_stores`（含二次复检与冷却期），并在机器意外重启上线后自动推送通知/Webhook（`NOTIFY_ON_BOOT=1`）。 | 安装时管理员授权 |
| **全卷磁盘空间 & APFS 快照瘦身** | 监控 `/` 与所有可写外置卷的真实非可清除剩余空间，检测本地 APFS 快照数量并支持一键 `tmutil thinlocalsnapshots` 安全瘦身（不碰用户文件）。 | 瘦身时管理员授权 |
| **异常进程预警** | 仅在检测到持续高 CPU 或 `stuck` 卡死进程时浮现（平时零视觉干扰），当前用户进程支持安全一键 **结束**。 | 普通用户 |
| **Spotlight 逐卷索引管理** | 逐卷开关本地/外置磁盘 Spotlight 索引、清理/重建索引缓存（`mdutil -E`），对系统盘 `/` 提供内联二次确认防误触。 | 变更时管理员授权 |
| **远程 Webhook 告警** | 支持 **飞书 / Lark**、**Slack**、**Discord** 与 **通用 JSON**（强制 HTTPS），支持一键剪贴板粘贴与连通性测试（含已保存的 `0600` 宿主机 Webhook）。 | 保存时管理员授权 |
| **中英双语热切换** | 内置「跟随系统 / English / 简体中文」实时热切换，并自动同步后台守护通知与 Webhook 语言（`LANGUAGE=en\|zh`）。 | 普通用户 |

## 架构与安全设计

MacGuard 采用纯 Swift Package 结构（`MacGuardCore` 核心库 + `MacGuard` SwiftUI 应用），**零第三方依赖**：

```text
mac-guard/
├── Package.swift
├── Makefile
├── LICENSE
├── SECURITY.md
├── CHANGELOG.md
├── CONTRIBUTING.md
├── README.md
├── README.zh-CN.md
├── .github/
│   ├── workflows/
│   │   ├── ci.yml                           # macOS CI：bash -n、swift test、Universal 打包
│   │   └── release.yml                      # Tag 发布：Universal zip + SHA256SUMS + GitHub Release
│   └── ISSUE_TEMPLATE/                      # 结构化 Bug 报告与需求建议模板
├── assets/
│   ├── AppIconSource.png                    # 1024x1024 母版图标（Braun 24/7 翻页钟风格）
│   ├── AppIconPreview.png                   # macOS HIG 圆角矩形图标预览
│   ├── screenshot-hero.png                  # 英文版浅色/深色概览与 24×7 主机页展示
│   └── screenshot-hero-zh.png               # 中文版浅色/深色概览与 24×7 主机页展示
├── scripts/
│   ├── generate-icon.swift                  # 生成 macOS HIG 图标与多尺寸 AppIcon.icns
│   └── package-app.sh                       # Release 构建、图标打包、Info.plist、去隔离与签名
├── Sources/
│   ├── MacGuardCore/                        # 纯核心层：系统采样、KeepAwake、Webhook、守护与 Spotlight
│   │   ├── Models.swift
│   │   ├── SystemMetricsCollector.swift
│   │   ├── KeepAwakeController.swift
│   │   ├── WebhookNotifier.swift
│   │   ├── GuardService.swift
│   │   └── Resources/
│   │       ├── macguard-watchdog.sh
│   │       ├── macguard-watchdog.conf
│   │       └── io.github.macguard.watchdog.plist
│   └── MacGuard/                            # 原生 macOS 13+ SwiftUI MenuBarExtra 界面
│       ├── MacGuardApp.swift
│       ├── L10n.swift
│       ├── GuardViewModel.swift
│       ├── MenuBarLabelView.swift
│       ├── PopoverContentView.swift
│       └── SettingsSubView.swift
└── Tests/
    └── MacGuardTests/                       # MacGuardCore 单元测试
```

### 安全与稳定性原则

- **绝不自动杀用户应用**：Swap 偏高、磁盘告急或异常用户进程只做预警，只有你明确点击 **结束** 时才会向用户进程发送终止信号。
- **严格权限隔离**：日常采样、防休眠（`IOPMAssertion`）与 UI 全程以普通用户权限运行；仅在安装守护、写入策略、切换 Spotlight、APFS 快照瘦身、保存 Webhook 或应用 7×24 插电 `pmset` 策略（`sleep`/`disksleep`/`womp` 及台式 Mac 的 `autorestart`）时通过 macOS 原生弹窗请求管理员授权。
- **凭据最小暴露**：Webhook URL 强制 `https://`，**绝不**写入明文 `UserDefaults`，仅落盘到 root 专属 `0600` 配置文件；保存成功后输入框自动清空。
- **防抖动自愈机制**：重启超标 `fseventsd` / `mds` / `mds_stores` 前会经过延迟复检，并强制执行可配置的单进程冷却期，避免反复重启风暴。
- **电源断言干净释放**：切换防休眠模式、触发低电量保护或退出 MacGuard 时，均会干净释放所有 `IOPMAssertion`。

完整的权限边界清单、宿主机文件路径与纯命令行彻底卸载指令见 [SECURITY.md](SECURITY.md)。

## 环境要求

- **macOS 13.0 (Ventura)** 及以上（Apple Silicon 与 Intel 通用 Universal 包）
- 如需从源码自行编译：**Swift 5.9+**（Xcode 15+ 或对应 Command Line Tools）

## 快速安装

### 方式一：直接下载预编译 Universal 应用（推荐）

1. 前往 [Releases 最新版本](https://github.com/Alenryuichi/mac-guard/releases/latest) 下载 **`MacGuard-v*-universal.zip`**（同时原生支持 Apple Silicon 与 Intel Mac）。
2. 解压并将 `MacGuard.app` 拖入 `/Applications`。
3. **首次打开说明（ad-hoc 签名）**：开源预编译包采用本地 ad-hoc 签名而非 Apple 付费公证；首次启动前请先清除下载隔离属性，避免 macOS Gatekeeper 提示「已损坏」：

```bash
xattr -cr /Applications/MacGuard.app && open /Applications/MacGuard.app
```

4. *（可选）* 结合 Release 页附带的 `SHA256SUMS.txt` 校验压缩包完整性：

```bash
shasum -a 256 -c SHA256SUMS.txt
```

### 方式二：从源码编译安装

```bash
git clone https://github.com/Alenryuichi/mac-guard.git
cd mac-guard

# 打包并安装至 /Applications/MacGuard.app
make install && open /Applications/MacGuard.app
```

其他构建命令：

```bash
make test           # 运行单元测试
make build          # Debug 构建
make app            # Release 构建并打包签名到 build/MacGuard.app
make app-universal  # 构建 Universal（arm64 + x86_64）通用包
make run            # 构建并直接启动 build/MacGuard.app
make clean          # 清理构建产物
```

### 自定义 Bundle ID、版本号与签名身份

`scripts/package-app.sh` 支持通过环境变量覆盖，方便 Fork、企业分发或 Developer ID 公证签名：

```bash
BUNDLE_ID="com.example.macguard" \
APP_VERSION="1.0.0" \
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
./scripts/package-app.sh
```

默认 `BUNDLE_ID` 为 `io.github.macguard.app`，`SIGN_IDENTITY` 为 `-`（本地 ad-hoc 签名）。

> **关于开机自启**：`SMAppService.mainApp` 要求应用已打包并安装至 `/Applications/MacGuard.app`（执行 `make install` 即可）。

## 后台守护安装路径

在 MacGuard 内点击 **安装后台守护**（经 macOS 管理员授权）后，相关文件会部署到标准系统路径：

| 用途 | 路径 |
| --- | --- |
| 守护巡检脚本 | `/usr/local/libexec/macguard-watchdog.sh` |
| 守护策略配置 | `/usr/local/etc/macguard-watchdog.conf` |
| Webhook 密钥配置（`0600`） | `/usr/local/etc/macguard-watchdog.webhook` |
| LaunchDaemon 描述文件 | `/Library/LaunchDaemons/io.github.macguard.watchdog.plist` |
| 运行日志 | `/var/log/macguard-watchdog.log` |

如需完整清理卸载，打开 **偏好设置 → 守护服务管理** 点击 **卸载守护** 即可。

## 远程 Webhook 告警

支持将后台守护清理、磁盘/Swap 预警与开机重启通知推送到：

- **飞书 / Lark**（`feishu`）
- **Slack**（`slack`）
- **Discord**（`discord`）
- **通用 JSON**（`generic`，发送包含 `title`、`message` 与时间戳的 JSON 请求）

### 配置步骤

1. 打开 MacGuard → **偏好设置**（齿轮图标）→ **远程告警**。
2. 选择对应的 **推送渠道**。
3. 粘贴你的 `https://` Webhook 地址（或直接点击 **粘贴**）。
4. 点击 **测试发送** 验证连通性。
5. 点击 **保存 Webhook**（管理员授权后写入 root 专属 `0600` 文件，输入框清空，状态切换为 **已配置 (0600)**）。

随时可点击 **清除** 删除宿主机上的 Webhook 配置。

## 参与贡献与开源协议

欢迎提交 Issue 与 PR，详见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [CHANGELOG.md](CHANGELOG.md)。

基于 [MIT License](LICENSE) 开源。Copyright © 2026 MacGuard Contributors.
