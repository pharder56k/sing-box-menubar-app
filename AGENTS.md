# sing-box-menubar-app · 开发基线（AGENTS.md）

> 权威立项与阶段规划文档见 [sing-box-menubar-app-初步计划.md](./sing-box-menubar-app-初步计划.md)。

## 1. 项目定位与边界
- **定位**：轻量原生 macOS 菜单栏遥控器 + 状态仪表盘，配合独立后台运行的 `sing-box` 裸核使用（目标覆盖 Mac Studio + MacBook Air）。
- **只做**：
  - 菜单栏状态图标（运行中 / 已停止 / 异常断开三态 + 可选核心更新静态蓝点）与实时上下行网速（3s 滑动平均、空闲自动隐藏）
  - 紧凑主面板（Direction B · 精密仪表盘精修版，336pt）：运行状态、核心版本与更新条、路由模式切换（规则 / 全局 / 直连）、三列等宽 `DOWNLOAD / UPLOAD / MEMORY` 实时遥测与双通道波形图、可折叠节点组（置顶优先）与内联延迟条/`PING` 测速、订阅流量余量
  - 后台 `sing-box` 服务安全启停与原生 `NSMenu` 右键菜单
  - 一键打开本机官方 Web Dashboard（`{apiBase}/dashboard/`，默认 `http://127.0.0.1:20124/dashboard/`）、复制终端代理环境变量
  - 独立 4-Tab 设置窗口（`通用` / `连接与密钥` / `核心与更新` / `订阅流量`），含 `SMAppService.mainApp` 登录自启、核心版本更新检查、只读 `route.rule_set` 与 `cache.db` 健康检查
- **不做**：不做规则编辑器、不做大而全代理客户端、不做 Electron/Tauri/GPUI、不做 Tailscale/Mihomo 适配、不再接入旧 Clash API（Zashboard 3.23.0+ 已放弃 sing-box）。

## 2. 已锁定的视觉与交互基线（Phase 0 定稿）
- **视觉方向**：**Direction B · 精密仪表盘精修版**，自动适配浅色与深色模式，采用细发丝分割线与紧凑仪表盘排版。
- **弹窗容器**：`336pt` 宽无边框非激活浮动 `NSPanel`（`.canJoinAllSpaces` + `.fullScreenAuxiliary`，点击外部通过全局+本地事件监听自动收起；`NSHostingView.sizingOptions = []`）。
  - macOS 26+ 使用原生 `NSGlassEffectView`，低版本 macOS 回退至 `NSVisualEffectView`。
- **主面板结构**：
  - 异常断开横幅（含一键重连） / 新版本提示条（`vX → vY`，查看 Release Notes / Phase 2 安全更新入口）
  - 顶栏：`SING-BOX CORE`、版本/更新状态、电源开关与 `ROUTING` 分段切换（规则 / 全局 / 直连）
  - 三列等宽遥测：`DOWNLOAD`（翠绿）/ `UPLOAD`（靛蓝）/ `MEMORY`（天蓝）+ 双通道实时波形图 + 本次会话流量 / 订阅配额条
  - 可折叠节点组：内联延迟进度条 + 分色 `ms` + `PING` 测速按钮 + 两步切换节点
  - 紧凑底栏：`127.0.0.1:20124` + `Dashboard ↗` + `Proxy Env` + `⚙`
- **右键菜单**：原生 `NSMenu`（状态与实时内存头、核心服务启停项、核心更新检查、路由模式、打开官方 Dashboard、复制代理环境变量、设置 `⌘,`、退出 `⌘Q`）。
- **设置窗口**：独立原生 macOS 窗口（580pt 宽，打开时自动关闭主面板），4 个工具栏标签页：
  1. `通用`：`SMAppService.mainApp` 登录项自启、Phase 2 `LaunchDaemon` 开机自启开关、菜单栏网速与空闲隐藏开关、置顶节点组管理
  2. `连接与密钥`：单一 `sing-box` 官方 API 地址（默认 `http://127.0.0.1:20124`，仅允许回环地址）、单一 Keychain Bearer 密钥、`测试连接`、终端代理环境变量模板
  3. `核心与更新`：当前/最新稳定版检测（GitHub Releases `SagerNet/sing-box`）、检查频率（每日/每周/手动）、菜单栏更新蓝点开关、`route.rule_set` 与 `cache.db` 只读健康状态（Phase 2 扩展带备份强制刷新）
  4. `订阅流量`：Phase 3 订阅接口配置与余量展示预览

## 3. 技术栈与本机编译约束
- **语言与框架**：原生 Swift 6，**AppKit + SwiftUI 混合架构**（AppKit 负责 `NSStatusItem` / `NSMenu` / 非激活浮动 `NSPanel` / 独立设置窗口，SwiftUI 负责面板与设置页 UI），**零第三方 SwiftPM 依赖**，仅使用 Apple 系统框架（`Foundation` / `AppKit` / `SwiftUI` / `Security` / `ServiceManagement` / `Combine`）。
- **工具链实况**：本机 Mac Studio 仅安装 Command Line Tools（`Apple Swift 6.4.2`，**无完整 Xcode**，`xcodebuild` 不可用）。工程必须以 **SwiftPM（`Package.swift`）** 组织，使用 `swift build` / `swift test` 编译验证，并通过 `scripts/package-app.sh` 组装原生 `.app` 包与本地 ad-hoc 签名，禁止依赖 `.xcodeproj`。
- **锁定通信协议（sing-box 1.14 原生 `type: "api"`）**：
  - 彻底废弃旧 Clash API（`127.0.0.1:20123`）。
  - 单端口直连 `http://127.0.0.1:20124`（仅允许 `127.0.0.1` / `localhost` / `::1`），单一 Keychain Bearer 密钥（`Authorization: Bearer <secret>`）。
  - 采用零依赖原生 Swift Protobuf 线编码 + gRPC-Web 5 字节帧编解码器，调用 `daemon.StartedService`（`GetVersion`、`SubscribeStatus`、`SubscribeGroups`、`SelectOutbound`、`URLTest`、`GetClashModeStatus`、`SubscribeClashMode`、`SetClashMode`）。
  - 官方 Web Dashboard 地址固定派生为 `{apiBase}/dashboard/`。
  - 面板关闭时立即取消非必要的流式订阅（暂停内存与节点组订阅，仅在开启菜单栏网速显示时维持轻量节流状态流）。

## 4. 分阶段路线
- **Phase 0（已定稿）**：锁定 Direction B（精密仪表盘精修版）、原生 `type: "api"` gRPC-Web 架构与 4-Tab 设置页原型。
- **Phase 1（已完成）**：零第三方依赖 SwiftPM 原生原型 — 直连 `127.0.0.1:20124` gRPC-Web API、Keychain 密钥管理、Direction B 面板、原生右键菜单、实时内存与网速、GitHub Releases 更新提醒、只读 Rule-Set 检查、`SMAppService.mainApp` 登录自启。
- **Phase 2（已完成）**：`sing-box` 裸核 `launchd` 独立目录迁移、安全启停与核心热更新。
  - **重要技术说明（ad-hoc 签名约束）**：由于本机无 Developer ID 签名，ad-hoc 签名应用无法直接注册 `SMAppService.daemon`；Phase 2 采用受控本地 `LaunchDaemon` + Unix Domain Socket（权限 `600`，`LOCAL_PEERCRED` UID 校验，显式配置 `WorkingDirectory`，严禁明文免密 `sudoers`）封装启停/重启、4 步安全核心升级（SHA256 校验 → 备份旧二进制 → `sing-box check` → 原子替换重启 + 失败回滚）及带 `cache.db` 备份的 Rule-Set 强制刷新。
- **Phase 3（已完成）**：
  - 互斥接管模式切换（`TUN` ↔ `系统代理`）：派生只读去 TUN 运行配置 `.runtime/active-config.json`（`0700`/`0600`），不修改源 `config.json`，`stopCore`/`shutdown`/切回 TUN/卸载脚本均强制关闭系统代理防断网；主面板提供 `接管 [TUN | 系统代理]` 与 `TUN RUNNING` / `PROXY RUNNING` 状态，右键菜单提供互斥单选项。
  - 订阅流量余量查询（`SubscriptionQuotaService`）：优先 `HEAD`/`GET` 解析 `Subscription-Userinfo` 响应头，支持常见 JSON 回退；不支持时诚实回退展示本次会话流量。
  - 离线内嵌核心与一键初始化向导：`scripts/package-app.sh` 支持 `--bundle-core`（0755 去 SUID/SGID）与 `--dmg`，内置托管脚本；缺失托管环境时提供严格单引号转义的 macOS 管理员授权一键初始化向导。
  - 双机私有 Git 配置同步（`ConfigSyncService`）：可选绑定本地 `sing-box-config` 仓库，支持只读状态检查、`git pull --ff-only` 安全拉取及 `sing-box check` 校验后推送。

## 5. 工程与安全红线
1. **禁止双核心冲突**：任何时刻本机只能运行 **1 个** `sing-box` TUN 核心进程；切换/调试前必须确认旧进程已彻底退出。
2. **改前必备份、生效前必校验**：修改 `config.json`、`cache.db` 或 `launchd plist` 前必须留带时间戳备份，配置改动必须通过 `sing-box check` 校验。
3. **API 与密钥安全**：官方 API 仅允许监听与连接回环地址（`127.0.0.1` / `localhost` / `::1`），客户端强制拒绝非回环主机，严禁暴露 `0.0.0.0`；任何 API 密钥、订阅 Token 仅存 macOS Keychain（`com.harder.sing-box-menubar`）或权限 `600` 的本机文件，**严禁写入 Git 仓库、源码或日志**。
4. **保留回退手段**：Phase 2 稳定运行数天并经 Harder 确认前，**严禁卸载 `GUI.for.SingBox`**。
5. **权限最小化**：网页面板只观察与切节点，不具备启停系统服务权限；Phase 1 客户端仅做只读配置检测与 API 控制，绝不写入 `config.json` 或操纵系统守护进程。

## 6. 协作约定
- 称呼规范：统一称呼 **Harder** 或「你」，严禁称呼「主人」。
- 推送代码、部署、修改系统级配置前先本地展示 diff 或待执行命令，确认后再执行。
