# SingBoxMenuBar

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![Release v0.4.4](https://img.shields.io/badge/Release-v0.4.4-brightgreen)](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.4.4)

[中文](README.md) | [English](README_EN.md)

> 轻量原生 macOS 菜单栏遥控器 + 状态仪表盘：配合自备的 **sing-box 1.14+ 裸核配置**，
> 在菜单栏里看实时网速、切路由模式/节点、启停核心、互斥切换 TUN 与系统代理，
> 并管理核心与应用自身的更新 —— 零第三方依赖，8GB 内存的 MacBook Air 也跑得轻快。

<div align="center">
  <img src="docs/assets/preview-light.png" width="330" alt="浅色模式演示面板" />
  <img src="docs/assets/preview-dark.png" width="330" alt="午夜深海蓝深色模式演示面板" />
</div>
<p align="center"><i>演示数据面板（通用示例节点名，非真实截图）；方向 B · 精密仪表盘精修版，深/浅双模式自动适配。</i></p>

## 这是什么 / 不是什么

- **是**：一个只做「看状态 + 切模式/节点 + 安全启停」的原生遥控器。通信直连
  sing-box 1.14 官方 gRPC-Web API（单端口 `127.0.0.1:20124` + macOS Keychain 密钥，
  零依赖手写 Protobuf）；启停/升级等特权操作由独立的 `SingBoxHelper` 守护进程（Unix
  Socket + UID 校验）执行，UI 进程永不直接跑 `sudo`。
- **不是**：不是规则编辑器，不是大而全代理客户端，不适配 Tailscale/Mihomo 内核，
  不再接入旧 Clash API（`127.0.0.1:20123`，Zashboard 3.23.0+ 已放弃 sing-box）。
  你仍然需要一份自己维护的 sing-box 1.14+ 配置（或从下方多端模板起步）。

核心体验一览：三态菜单栏图标 + 可选网速数字（3 秒滑动平均、空闲自动隐藏）；
336pt 非激活浮动面板（含 `DOWNLOAD / UPLOAD / MEMORY` 三列等宽遥测与双通道波形图、
路由三段切换 `规则/全局/直连`、`接管 [TUN | 系统代理]` 互斥切换、可折叠节点组与内联延迟测速、
订阅流量余量条）；TUN 模式下自动**托管/还原系统 DNS**；应用内免密自更新（校验失败自动回滚）；
缺失托管环境时一键**装机向导**（单次管理员授权，可用离线内置内核 DMG 完成）。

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

从 [Releases](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.4.4)
下载 `SingBoxMenuBar-0.4.4.dmg` 与同名 `.sha256`，校验后打开 DMG 把 App 拖入
`/Applications`：

```bash
shasum -a 256 SingBoxMenuBar-0.4.4.dmg   # 应与 .sha256 文件一致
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

## 进阶：多设备配置同步

想在多台 Mac 间同步同一份规则、并让 iPad/安卓一键更新订阅？基于脱敏模板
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
  面板关闭时自动退订流式数据，是刻意按 8GB MacBook Air 的低内存目标设计的。

## 参与贡献

开发约束（SwiftPM 零第三方依赖、五条安全红线、CLT 编译方式、发版流程）见
[CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

MIT，见 [LICENSE](LICENSE)。注意：若你通过 `--bundle-core` 或 DMG 内置了 sing-box 核心，
该核心本身遵循 GPL-3.0（见上游 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)）。
