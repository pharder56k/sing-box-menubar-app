<div align="center">

<img src="docs/assets/hero-banner.webp" width="100%" alt="SingBoxMenuBar v0.6.12 — 纯原生 Swift macOS 菜单栏控制中心" />

<br /><br />

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0F172A?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 6 · Zero Deps](https://img.shields.io/badge/Swift_6-Zero_Deps-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Latest Release](https://img.shields.io/github/v/release/pharder56k/sing-box-menubar-app?style=flat-square&color=0891B2&label=Release)](https://github.com/pharder56k/sing-box-menubar-app/releases/latest)
[![Homebrew Cask](https://img.shields.io/badge/Homebrew-Cask-D97706?style=flat-square&logo=homebrew&logoColor=white)](#快速安装)
[![License: MIT](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)

**简体中文** · [English](README_EN.md)

[实机动态预览](#实机动态预览) · [深浅色全览](#深浅色全览) · [快速安装](#快速安装) · [双机云同步](#双机云同步) · [安全架构](#安全架构)

<br />

<p align="center">
  面向自备 <strong>sing-box 1.14+ 裸核配置</strong> 的纯原生 macOS 菜单栏控制中心——<br />
  实时网速、模式/节点切换、安全启停、TUN/系统代理互斥接管、双 Mac 端到端加密云同步与空闲静默升级，<br />
  零第三方依赖，8GB MacBook Air 同样轻快。
</p>

</div>

---

## 实机动态预览

<table align="center">
  <tr>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/motion-flow.webp" width="100%" alt="流光玻璃 · Flow 实机原生动效（深浅自动切换）" />
    </td>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/motion-tactile.webp" width="100%" alt="复古硬件 · Tactile 实机原生动效（深浅自动切换）" />
    </td>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/motion-classic.webp" width="100%" alt="经典仪表 · Classic 实机原生动效（深浅自动切换）" />
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top" align="center">
      <b>流光玻璃 · Flow（默认）</b>
      <br />
      <sub>单色青光丝呼吸律动与实时双通道波形</sub>
      <br />
      <code>single-hue&nbsp;pulse</code> <code>auto&nbsp;dark/light</code> <code>0%&nbsp;idle&nbsp;CPU</code>
    </td>
    <td width="33%" valign="top" align="center">
      <b>复古硬件 · Tactile</b>
      <br />
      <sub>阳极铝拉丝面板、32 柱液晶频谱与峰值包络</sub>
      <br />
      <code>32-band&nbsp;LED</code> <code>auto&nbsp;dark/light</code> <code>peak&nbsp;envelope</code>
    </td>
    <td width="33%" valign="top" align="center">
      <b>经典仪表 · Classic</b>
      <br />
      <sub>高密度紧凑仪表与一键全组测速光带扫掠</sub>
      <br />
      <code>dual&nbsp;waveform</code> <code>ping&nbsp;sweep</code> <code>compact&nbsp;density</code>
    </td>
  </tr>
</table>

<p align="center"><sub>以上均为脱敏演示数据下的 100% 原生 SwiftUI 实机逐帧录制，每 3 秒自动演示深/浅外观切换；面板关闭或断开连接时自动暂停全部动画与流式订阅，保持 0% 空闲 CPU。</sub></p>

## 深浅色全览

<details>
<summary><b>展开查看 3 套主题主面板静态高清全览（深 / 浅色 6 图）</b></summary>
<br />
<table align="center">
  <tr>
    <th align="center">流光玻璃 · Flow（默认）</th>
    <th align="center">复古硬件 · Tactile</th>
    <th align="center">经典仪表 · Classic</th>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/panel-flow-dark.webp" width="260" alt="流光玻璃 · Flow 主面板（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/panel-tactile-dark.webp" width="260" alt="复古硬件 · Tactile 主面板（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/panel-classic-dark.webp" width="260" alt="经典仪表 · Classic 主面板（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/panel-flow-light.webp" width="260" alt="流光玻璃 · Flow 主面板（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/panel-tactile-light.webp" width="260" alt="复古硬件 · Tactile 主面板（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/panel-classic-light.webp" width="260" alt="经典仪表 · Classic 主面板（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>展开查看统一 4-Tab Bento 设置中心（3 套主题 × 深 / 浅色 6 图全览）</b></summary>
<br />
<table align="center">
  <tr>
    <th align="center">流光玻璃 · Flow</th>
    <th align="center">复古硬件 · Tactile</th>
    <th align="center">经典仪表 · Classic</th>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/assets/settings-flow-dark.webp" width="260" alt="Flow 设置中心（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
    <td align="center">
      <img src="docs/assets/settings-tactile-dark.webp" width="260" alt="Tactile 设置中心（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
    <td align="center">
      <img src="docs/assets/settings-classic-dark.webp" width="260" alt="Classic 设置中心（深色）" />
      <br />
      <sub>深色模式</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/assets/settings-flow-light.webp" width="260" alt="Flow 设置中心（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
    <td align="center">
      <img src="docs/assets/settings-tactile-light.webp" width="260" alt="Tactile 设置中心（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
    <td align="center">
      <img src="docs/assets/settings-classic-light.webp" width="260" alt="Classic 设置中心（浅色）" />
      <br />
      <sub>浅色模式</sub>
    </td>
  </tr>
</table>
</details>

---

## 核心定位与体验（v0.6.12）

- **是什么**：专注「状态遥测 + 模式/节点切换 + 安全启停 + 双机云同步」的原生遥控器。直连 sing-box 1.14 官方 gRPC-Web API（单回环端口 `127.0.0.1:20124` + macOS Keychain 密钥 + 零依赖手写 Protobuf），特权操作统一交给独立 `SingBoxHelper` 守护进程（Unix Socket + UID 校验），UI 进程永不执行 `sudo`。
- **不是什么**：不是规则编辑器，不是大而全代理客户端，不适配 Tailscale / Mihomo 内核，不再接入已停止维护的旧 Clash API（`127.0.0.1:20123`，Zashboard 3.23.0+ 已放弃 sing-box）。你需要一份自己维护的 sing-box 1.14+ 配置（或使用下方多端模板起步）。

| 能力维度 | 关键细节 |
| --- | --- |
| **原生中英双语** | 默认跟随系统语言，偏好设置内一键无重启热切换，菜单栏、浮动面板与设置窗口即时生效 |
| **三主题 + Bento 设置** | `Flow` / `Tactile` / `Classic` 全套适配浅/深双色，`356pt` 非激活浮动面板 + 统一 4-Tab Bento 设置中心实时预览切换 |
| **高效操控与 0% 空闲** | 三态菜单栏图标与 3 秒滑动网速、`DOWNLOAD / UPLOAD / MEMORY` 等宽遥测、路由三段切换（`规则 / 全局 / 直连`）、`TUN \| 系统代理` 互斥接管、防挤压策略组、全组一键测速与订阅余量条 |
| **安全接管与装机向导** | TUN 模式自动托管/还原系统 DNS；停用核心必定还原系统代理防断网；单次管理员授权一键初始化托管环境，支持离线内置核心 DMG |
| **独立空闲静默升级** | App 与 `sing-box` 核心各自独立支持空闲自动静默升级：保留结构化版本亮点提示，关闭窗口后免密校验替换并重启，异常自动熔断回滚 |

---

## 快速安装

### 方式 1：Homebrew Cask（推荐）

```bash
brew install --cask pharder56k/tap/sing-box-menubar
```

### 方式 2：GitHub Releases DMG

从 [Releases](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.12) 下载 `SingBoxMenuBar-0.6.12.dmg` 与 `.sha256`，校验后拖入 `/Applications`：

```bash
shasum -a 256 SingBoxMenuBar-0.6.12.dmg   # 应与 .sha256 文件一致
```

> [!IMPORTANT]
> 本应用为 ad-hoc 签名、**无 Apple Developer 公证**。首次打开若提示「已损坏」或「无法验证开发者」，请先解除 quarantine 再打开：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app
> ```

### 方式 3：从源码构建（零 Xcode，仅需 Command Line Tools）

```bash
xcode-select --install        # 若尚未安装 CLT
git clone https://github.com/pharder56k/sing-box-menubar-app.git
cd sing-box-menubar-app
swift build -c release
./scripts/package-app.sh --dmg
# 离线装机包（内置 sing-box 核心，适合新 Mac 无网初始化）：
./scripts/package-app.sh --bundle-core /path/to/sing-box --dmg
```

### 用 AI Agent 一键安装与配置

把下面整段提示词发给本机运行的 AI 编程 Agent（Claude Code / Codex / Antigravity / Cursor / Orca 等）：

```text
请按 https://github.com/pharder56k/sing-box-menubar-app/blob/main/docs/AGENT_SETUP.md
的步骤帮我在这台 Mac 上安装 SingBoxMenuBar 并配置 sing-box 1.14+（单机模式即可）。
先执行只读探测（芯片架构、macOS 版本、20124 端口占用、TUN/代理冲突进程、
Tailscale/LuLu 是否安装），发现冲突先停下来告诉我；
涉及 sudo、改系统 DNS、装/卸代理前必须先向我确认；
不要把任何节点密钥、订阅内容或 Keychain 密钥写入 Git、日志或输出给我看；
每一步做完后跑闭环验收命令并把结果简明汇报给我。
```

完整步骤（探测、单机/多端路径、验收、故障表）见 **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)**；Agent 索引文件见 [`llms.txt`](llms.txt)。

### 3 分钟上手（单机模式）

1. 打开 App → 若提示未初始化托管环境，点击一键装机向导并输入一次管理员密码，自动将 `SingBoxHelper` 与 `sing-box` 核心安装至 `/Library/Application Support/sing-box-menubar/`（配置 `0600`、目录 `0700`）。
2. 在 **设置 → 连接与密钥** 确认官方 API 地址为 `http://127.0.0.1:20124`（仅允许回环地址），按 `config.json` 中 `services[].api.secret` 写入 Keychain 密钥并点击「测试连接」。
3. 确认配置包含 TUN 入站与 `type: "api"` 服务后开启电源开关：TUN 模式自动托管系统 DNS；切换「系统代理」会互斥关闭 TUN 并接管系统 HTTP/HTTPS/SOCKS 代理，停止核心时自动还原防断网。

---

## 双机云同步

在 **设置 → 云同步** 开启后，即可让两台 Mac（如 Mac Studio 与 MacBook Air）自动保持配置与偏好一致：

- **双同步引擎**：内置 **iCloud Drive 目录**（免付费开发者证书、原生同步 + `kqueue` 秒级目录监听）与 **WebDAV**（坚果云 / NAS / Nextcloud）两种后端。
- **端到端加密**：全部同步负载均经系统原生 **CryptoKit AES-256-GCM** 加密，口令仅存于各自 Mac 的本地 Keychain，云端零明文。
- **防乒乓共享指纹**：剔除本机差异字段计算归一化指纹，杜绝双机互相触发循环同步。
- **安全校验与冲突保护**：核心配置更新先经 `SingBoxHelper` 执行 `sing-box check` 校验并自动备份，空闲时热重载；校验或重载失败自动回滚，双机同时修改时弹出直观二选一冲突提示，绝不静默覆盖。

> **进阶（含 iPad / Android 多端同步）**：若需多台 Mac 统一编排规则并向移动端分发订阅，可基于脱敏模板 [`templates/multi-device-sync/`](templates/multi-device-sync/) 搭建私有配置仓（本地编译 + GitHub Actions 校验 + Cloudflare KV 分发），步骤见 **[docs/MULTI_DEVICE_SYNC.md](docs/MULTI_DEVICE_SYNC.md)**。

---

## 安全架构

- **权限隔离**：UI 进程无 root 权限；所有核心启停、配置校验、DNS 托管与内核升级均通过 Unix Domain Socket（严格校验调用方 UID）委托给独立 `SingBoxHelper`。
- **与 Tailscale 共存（黄金配置）**：执行 `Tailscale set --accept-dns=false`，并在 `/etc/resolver/ts.net` 为 `ts.net` 单独指定 Tailscale DNS（如 `100.100.100.100`），避免 MagicDNS 抢占系统 resolver #1。
- **与 LuLu 等出站防火墙共存**：在 LuLu 勾选 **Allow DNS Traffic**，并放行 SingBoxMenuBar 与 `sing-box` 核心出站连接。
- **与 Clash / Mihomo / GUI.for.SingBox 互斥**：同一时刻仅允许 **1 个** TUN 核心运行；检测到外部 `sing-box` 进程时面板会亮起冲突横幅，请先退出其他 TUN 客户端。
- **为何锁定 20124 gRPC-Web API**：sing-box 1.14 原生提供 `type: "api"` gRPC 服务，旧 Clash API（20123）在新版核心已不再维护。
- **系统要求**：macOS 14 (Sonoma) 及以上、Apple Silicon，针对 8GB MacBook Air 低内存与 0% 空闲能耗优化。

---

## 参与贡献与许可证

- 开发约束（SwiftPM 零第三方依赖、五条安全红线、CLT 编译与发版流程）见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 代码采用 **MIT** 许可证，见 [LICENSE](LICENSE)。若通过 `--bundle-core` 或 DMG 内置 `sing-box` 核心，该核心遵循 **GPL-3.0**（上游 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)）。
