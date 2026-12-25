# sing-box-menubar-app · 开发基线（AGENTS.md）

> 权威立项文档见 [sing-box-menubar-app-初步计划.md](./sing-box-menubar-app-初步计划.md)。

## 1. 项目定位与边界
- **定位**：轻量原生 macOS 菜单栏遥控器 + 状态仪表盘，配合独立后台运行的 `sing-box` 裸核使用（目标覆盖 Mac Studio + MacBook Air）。
- **只做**：菜单栏状态图标与实时上下行网速（3s 滑动平均）、紧凑主面板（运行状态、当前出口/节点、节点组切换与测速、订阅流量余量）、后台 `sing-box` 服务安全启停与右键菜单、一键打开本机官方 Web Dashboard（`http://127.0.0.1:20124/dashboard/`）。
- **不做**：不做规则编辑器、不做大而全代理客户端、不做 Electron/Tauri/GPUI、不做 Tailscale/Mihomo 适配。

## 2. 技术栈与本机编译约束
- **语言与框架**：原生 Swift，**AppKit + SwiftUI 混合架构**（AppKit 负责 `NSStatusItem`/右键菜单/`NSPopover` 或 `NSPanel`，SwiftUI 负责面板内 UI），**尽量零第三方依赖**，仅用系统框架（`Foundation`/`AppKit`/`SwiftUI`/`Security`/`ServiceManagement` 等）。
- **工具链实况**：本机 Mac Studio 仅安装 Command Line Tools（`Apple Swift 6.4.2`，**无完整 Xcode**，`xcodebuild` 不可用）。工程必须以 **SwiftPM（`Package.swift`）** 组织，使用 `swift build` / `swift test` 编译验证，并用脚本组装原生 `.app` 包与本地签名，禁止依赖 `.xcodeproj`。
- **关键本地接口（过渡期）**：
  - Clash API：`127.0.0.1:20123`（带密钥）
  - 官方 Dashboard：`http://127.0.0.1:20124/dashboard/`（独立密钥，仅回环监听）
  - 订阅流量接口参考（Phase 3 核查）：`Subscription-Userinfo` 响应头 / 本机统计接口

## 3. 分阶段路线
- **Phase 0（先看图再写代码）**：参考 Hopiris 信息布局但**彻底重新设计视觉风格**，先输出 1–2 套高美学交互原型（浅色/深色、运行中/已停止/异常态 + 右键菜单）给 Harder 拍板，定稿后再写业务代码。
- **Phase 1**：只读仪表盘 + 节点切换与测速原型（不动现网代理核心，直连 `127.0.0.1:20123`，密钥入 macOS Keychain，关闭面板即停非必要流式订阅）。
- **Phase 2**：`sing-box` 裸核 `launchd` 独立目录迁移与安全启停（严禁明文免密 `sudoers`）。
- **Phase 3**：订阅流量余量展示与双机（Mac Studio + MacBook Air）打包部署脚本。

## 4. 工程与安全红线
1. **禁止双核心冲突**：任何时刻本机只能运行 **1 个** `sing-box` TUN 核心进程；切换/调试前必须确认旧进程已彻底退出。
2. **改前必备份、生效前必校验**：修改 `config.json` 或 `launchd plist` 前必须留带时间戳备份，配置改动必须通过 `sing-box check` 校验。
3. **API 与密钥安全**：Clash API 与 Dashboard API 仅允许监听 `127.0.0.1`，严禁暴露 `0.0.0.0`；任何 API 密钥、订阅 Token 仅存 macOS Keychain 或权限 `600` 的本机文件，**严禁写入 Git 仓库、源码或日志**。
4. **保留回退手段**：Phase 2 稳定运行数天并经 Harder 确认前，**严禁卸载 `GUI.for.SingBox`**。
5. **权限最小化**：网页面板只观察与切节点，不具备启停系统服务权限。

## 5. 协作约定
- 称呼规范：统一称呼 **Harder** 或「你」，严禁称呼「主人」。
- 推送代码、部署、修改系统级配置前先本地展示 diff 或待执行命令，确认后再执行。
