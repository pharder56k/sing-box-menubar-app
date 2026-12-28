# SingBoxMenuBar

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![Release v0.6.6](https://img.shields.io/badge/Release-v0.6.6-brightgreen)](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.6)

[中文](README.md) | [English](README_EN.md)

> 轻量原生 macOS 菜单栏遥控器 + 状态仪表盘：配合自备的 **sing-box 1.14+ 裸核配置**，
> 在菜单栏里看实时网速、切路由模式/节点、启停核心、互斥切换 TUN 与系统代理、
> 双 Mac 端到端加密云同步，并免密静默更新核心与应用本身 —— 零第三方依赖，8GB 内存的 MacBook Air 也跑得轻快。

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/panel-flow-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/panel-flow-light.webp">
        <img src="docs/assets/panel-flow-dark.webp" width="260" alt="流光玻璃 (Flow)">
      </picture>
      <br />
      <sub><b>流光玻璃 · Flow（默认）</b></sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/panel-tactile-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/panel-tactile-light.webp">
        <img src="docs/assets/panel-tactile-dark.webp" width="260" alt="复古硬件 (Tactile)">
      </picture>
      <br />
      <sub><b>复古硬件 · Tactile</b></sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/panel-classic-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/panel-classic-light.webp">
        <img src="docs/assets/panel-classic-dark.webp" width="260" alt="经典仪表 (Classic)">
      </picture>
      <br />
      <sub><b>经典仪表 · Classic</b></sub>
    </td>
  </tr>
</table>
<p align="center"><i>三套内置主题均支持浅/深双色自动跟随系统外观；以上为脱敏演示数据下的真实原生 SwiftUI 渲染截图。</i></p>

<details>
<summary>展开查看统一 4-Tab Bento 设置中心（3 套主题 × 深/浅色全览）</summary>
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

## 这是什么 / 不是什么

- **是**：一个只做「看状态 + 切模式/节点 + 安全启停 + 双机同步」的原生遥控器。通信直连
  sing-box 1.14 官方 gRPC-Web API（单端口 `127.0.0.1:20124` + macOS Keychain 密钥，
  零依赖手写 Protobuf）；启停/校验/升级等特权操作由独立的 `SingBoxHelper` 守护进程（Unix
  Socket + UID 校验）执行，UI 进程永不直接跑 `sudo`。
- **不是**：不是规则编辑器，不是大而全代理客户端，不适配 Tailscale/Mihomo 内核，
  不再接入旧 Clash API（`127.0.0.1:20123`，Zashboard 3.23.0+ 已放弃 sing-box）。
  你仍然需要一份自己维护的 sing-box 1.14+ 配置（或从下方多端模板起步）。

### 核心体验一览（v0.6.6）

- **原生中英双语界面**：默认跟随系统语言（中文系统展示简体中文，非中文系统自动展示英文），支持在偏好设置内一键无重启热切换，菜单栏、浮动面板与设置窗口即时生效。
- **三套内置主题 + 统一 4-Tab Bento 设置中心**：内置 **流光玻璃 `Flow`**（默认）、**复古硬件 `Tactile`**、**经典仪表 `Classic`** 三套原生主题（均适配浅/深双色），搭配 `356pt` 非激活浮动面板与统一 4-Tab Bento 设置中心，支持在设置内实时预览与切换。
- **高效面板操控与零空闲功耗**：三态菜单栏图标 + 可选网速数字（3 秒滑动平均、空闲自动隐藏）；`DOWNLOAD / UPLOAD / MEMORY` 三列等宽遥测与双通道波形图、路由三段切换（`规则 / 全局 / 直连`）、`接管 [TUN | 系统代理]` 互斥切换、**防挤压策略组卡片**、**全组一键测速**与内联节点延迟测速、订阅流量余量条；面板隐藏或断开连接时严格暂停所有动画与流式订阅，保持 **0% 空闲 CPU**。
- **安全网络接管与装机向导**：TUN 模式下自动**托管/还原系统 DNS**；缺失托管环境时提供一键**装机向导**（单次管理员授权，支持离线内置内核 DMG）。
- **独立空闲自动静默升级**：应用本体与 `sing-box` 核心均支持独立的**「空闲自动静默升级」**开关——保持结构化版本亮点提示，窗口关闭空闲后通过 Helper 免密码校验、替换并重启；单版本若发生异常自动熔断降级并保留回滚能力。

## 🤖 用 AI Agent 一键安装与配置（推荐给 Mac 小白）

把下面这段提示词**整段复制**，发给任一 AI 编程 Agent（Claude Code / Codex /
Antigravity / Cursor / Orca 等在你 Mac 本机运行的 Agent）：

```text
请按 https://github.com/pharder56k/sing-box-menubar-app/blob/main/docs/AGENT_SETUP.md
的步骤帮我在这台 Mac 上安装 SingBoxMenuBar 并配置 sing-box 1.14+（单机模式即可）。
先执行只读探测（芯片架构、macOS 版本、20124 端口占用、TUN/代理冲突进程、
Tailscale/LuLu 是否安装），发现冲突先停下来告诉我；
涉及 sudo、改系统 DNS、装/卸代理前必须先向我确认；
不要把任何节点密钥、订阅内容或 Keychain 密钥写入 Git、日志或输出给我看；
每一步做完后跑闭环验收命令并把结果简明汇报给我。
```

英文版提示词见 [README_EN.md](README_EN.md)。完整步骤（探测、Path A 单机 / Path B 多设备、
验收、故障表）见 **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)**；给 Agent 的索引文件是根目录
[`llms.txt`](llms.txt)。

## 📥 安装（三种方式）

### 方式 1：Homebrew Cask（推荐）

```bash
brew tap pharder56k/tap
brew install --cask sing-box-menubar
```

### 方式 2：GitHub Releases DMG

从 [Releases](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.6)
下载 `SingBoxMenuBar-0.6.6.dmg` 与同名 `.sha256`，校验后打开 DMG 把 App 拖入
`/Applications`：

```bash
shasum -a 256 SingBoxMenuBar-0.6.6.dmg   # 应与 .sha256 文件一致
```

> [!IMPORTANT]
> 本应用为 ad-hoc 签名、**无 Apple Developer 公证**。首次打开若提示
> 「已损坏」或「无法验证开发者」，请先运行下面这条命令解除 quarantine，再正常打开 App：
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
# 离线装机包（内置 sing-box 核心，适合刚拿到新 Mac、无网络/不便下载核心时）：
./scripts/package-app.sh --bundle-core /path/to/sing-box --dmg
```

## 🚀 3 分钟快速上手（单机模式）

1. 打开 App → 若提示「尚未初始化托管环境」，点一键装机向导并输入一次管理员密码：
   它会把 `SingBoxHelper` 与 sing-box 核心装到
   `/Library/Application Support/sing-box-menubar/`（配置 0600、目录 0700）。
2. 在「设置 → 连接与密钥」确认官方 API 地址为 `http://127.0.0.1:20124`
   （仅允许回环地址），并按你的 `config.json` 里 `services[].api.secret` 填入
   Keychain 密钥（切勿明文抄进仓库），点「测试连接」。
3. 导入/确认你的 sing-box 1.14+ 配置已包含 TUN 入站与 `type: "api"` 服务，
   回到面板开启电源开关：TUN 模式会自动托管系统 DNS；切到「系统代理」会互斥关闭
   TUN 并接管系统 HTTP/HTTPS/SOCKS 代理，停用核心时一定会自动还原系统代理防断网。

## ☁️ 双 Mac 全自动云同步（双 Mac 首选）

在 **设置 → 云同步** 中开启即可让两台 Mac（例如 Mac Studio 与 MacBook Air）自动保持配置与偏好一致，无需手写脚本：

- **双同步引擎**：内置 **iCloud Drive 目录**（免 Apple 付费开发者证书、借助 macOS 原生同步与 `kqueue` 秒级目录监听）与 **WebDAV**（支持坚果云 / NAS / Nextcloud）两种后端，按需二选一。
- **端到端加密**：使用系统原生 **CryptoKit AES-256-GCM** 加密所有同步负载，同步口令仅安全存储在每台 Mac 的本地 Keychain 中，云端零明文泄露。
- **防乒乓归一化共享指纹**：剔除本机差异字段计算规范化指纹，杜绝双机互相触发循环同步。
- **静默应用与安全校验回滚**：App 偏好改动后自动同步；核心配置变更先经由 `SingBoxHelper` 执行 `sing-box check` 校验并自动备份，随后在空闲时自动热重载——校验或重载失败会自动回滚，双机同时改动产生冲突时弹出直观二选一提示，绝不静默覆盖。

## 进阶：多平台配置同步（含 iPad / Android）

除了上述内置双 Mac 云同步外，若你还想在多台 Mac 间统一编排规则、并让 iPad / 安卓一键更新订阅，可基于脱敏模板
[`templates/multi-device-sync/`](templates/multi-device-sync/) 建立你**私有**的配置仓库：
本地编译四端配置、GitHub Actions 校验、Cloudflare KV 分发移动端。
手把手步骤见 **[docs/MULTI_DEVICE_SYNC.md](docs/MULTI_DEVICE_SYNC.md)**，
模板自带 README 与干跑校验（见模板目录）。

## 常见冲突与 FAQ

- **与 Tailscale 共存（黄金配置）**：Tailscale 的 MagicDNS 会抢占系统 resolver #1，
  导致 sing-box 域名解析被劫持。推荐在每台 Mac 执行
  `Tailscale set --accept-dns=false`，并在 `/etc/resolver/ts.net` 中为 `ts.net`
  后缀单独指定 Tailscale 自己的 DNS（如 `100.100.100.100`），
  这样 sing-box 与 Tailscale 互不干扰。
- **与 LuLu 等出站防火墙共存**：LuLu 可能拦截 sing-box 委派的 UDP DNS 请求而表现为
  「能联网但域名全挂」。请在 LuLu 中勾选 **Allow DNS Traffic**，
  并放行 SingBoxMenuBar 与 sing-box 核心的出站连接。
- **与 Clash / Mihomo / GUI.for.SingBox 等 TUN 客户端互斥**：同一时刻只能有
  **1 个** TUN 核心进程在跑（双 TUN 必冲突：路由表互抢、DNS 互劫持、流量黑洞）。
  本 App 面板检测到外部 sing-box 进程会亮冲突横幅；请先彻底退出其他 TUN 客户端
  再由本机 Helper 启动。
- **为什么不用 Clash API**：sing-box 1.14 已原生提供 `type: "api"` gRPC 服务，
  且 Zashboard 3.23.0+ 已放弃 sing-box 后端支持，旧 Clash API（20123）在新版核心上
  不再维护；本项目因此锁定单端口 20124 直连。
- **最低系统版本与内存**：需要 macOS 14 (Sonoma) 或更高、Apple Silicon。
  面板关闭时自动退订流式数据并暂停动画（0% 空闲 CPU），是刻意按 8GB MacBook Air 的低内存目标设计的。

## 参与贡献

开发约束（SwiftPM 零第三方依赖、五条安全红线、CLT 编译方式、发版流程）见
[CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

MIT，见 [LICENSE](LICENSE)。注意：若你通过 `--bundle-core` 或 DMG 内置了 sing-box 核心，
该核心本身遵循 GPL-3.0（见上游 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)）。
