# sing-box 原生 macOS 菜单栏工具 · 开发计划（Phase 0 定稿同步版）

> 更新日期：2026-12-25（Asia/Shanghai）
> 适用范围：Mac Studio（M1 Max，主力开发与验证机）+ MacBook Air（后续双机同步使用）
> 文档用途：作为项目权威规划与研发基线，已同步 Phase 0 全部锁定决策。

---

## 一、项目定位与边界

### 1.1 要解决的问题
当前 Mac Studio 通过 `GUI.for.SingBox` 运行 `sing-box` 代理，但日常规则与配置均由 AI 协助修改，GUI 客户端显得冗余；同时日常仍需要一个轻量的系统状态栏入口，随时查看代理运行状态、核心内存占用、当前节点、实时网速、规则集与核心版本更新状态、订阅流量情况，并在需要时一键启停代理。

### 1.2 产品定位（做什么 / 不做什么）
- **定位**：轻量原生 macOS 菜单栏遥控器 + 状态仪表盘，配合独立后台运行的 `sing-box` 裸核使用。
- **要做**：
  - 菜单栏三态图标（运行中 / 已停止 / 异常断开）+ 可选更新提示静态蓝点 + 实时上下行网速（3 秒滑动平均、空闲可隐藏）
  - 点击展开 336pt 紧凑浮动面板（Direction B · 精密仪表盘精修版）：运行状态、核心版本与更新条、路由模式切换、`DOWNLOAD / UPLOAD / MEMORY` 三列实时遥测与双通道波形图、可折叠节点组切换与 `PING` 延迟测速、订阅流量余量
  - 后台 `sing-box` 服务安全启停与原生 `NSMenu` 右键快捷菜单
  - 一键跳转本机 `sing-box` 官方 Web Dashboard（`{apiBase}/dashboard/`）与复制终端代理环境变量
  - 独立 4-Tab 原生设置窗口（`通用` / `连接与密钥` / `核心与更新` / `订阅流量`），含 `SMAppService.mainApp` 登录自启、GitHub Releases 核心更新检查、`route.rule_set` 与 `cache.db` 只读健康检查
- **不做**：
  - **不做规则编辑器**（路由规则、规则集与配置文件继续由 AI 直接维护并以配置文件为唯一事实来源）
  - **不做大而全的代理客户端**（不内置订阅管理器、不打包 Electron / 浏览器内核）
  - **不做 Tailscale / Mihomo 适配**
  - **彻底放弃旧 Clash API（`127.0.0.1:20123`）**：由于 Zashboard 3.23.0+ 已放弃对 `sing-box` 的支持，本项目全链路切换到 `sing-box 1.14` 原生 `type: "api"`，不再维护双协议、双端口、双密钥。

---

## 二、本机现状与技术背景（2026-12-25 核实）

| 项目 | 当前环境 |
| :--- | :--- |
| **系统与芯片** | macOS 27.2.1（Build 26B131），Apple M1 Max / 32 GB RAM |
| **本地编译环境** | Apple Swift 6.4.2（`arm64-apple-macosx27.2.0`），仅安装 Command Line Tools（无完整 Xcode，使用 SwiftPM + 打包脚本） |
| **sing-box 核心** | `1.14.8`，当前走 **TUN 模式**（系统 SOCKS/HTTP 代理开关关闭） |
| **锁定本地接口** | `sing-box 1.14` 原生 `type: "api"`：`http://127.0.0.1:20124`（gRPC-Web + Protobuf，单一 `Authorization: Bearer <secret>` 密钥）；官方 Web Dashboard：`http://127.0.0.1:20124/dashboard/`（仅监听本机回环） |
| **现存目录（过渡期）** | `~/Library/Application Support/GUI.for.SingBox/sing-box/`（Phase 2 迁出独立目录与 `LaunchDaemon` 解耦） |
| **目标设备** | Mac Studio（主力）+ MacBook Air（共用同一应用，独立配置与 Keychain 密钥） |

---

## 三、技术选型与架构结论

### 3.1 确定的技术栈
- **语言与框架**：原生 **Swift 6**，采用 **AppKit + SwiftUI** 混合架构
  - `AppKit` 负责 `NSStatusItem`、原生右键 `NSMenu`、无边框非激活浮动 `NSPanel`（macOS 26+ `NSGlassEffectView` / 低版本 `NSVisualEffectView` 回退、`NSHostingView.sizingOptions = []`）以及独立设置窗口
  - `SwiftUI` 负责主面板与 4-Tab 设置页内部视图
- **零第三方依赖**：仅使用 Apple 系统框架（`Foundation` / `AppKit` / `SwiftUI` / `Security` / `ServiceManagement` / `Combine`），自研极简 Protobuf 线编码与 gRPC-Web 5 字节帧编解码器，保持体积小、编译快、常驻内存低。
- **通信协议（已锁定）**：
  - 直连 `sing-box 1.14` 原生 `daemon.StartedService`（gRPC-Web over `URLSession`，`Content-Type: application/grpc-web+proto`，`X-Grpc-Web: 1`，`Authorization: Bearer <secret>`）。
  - 客户端强制回环校验：仅允许 `127.0.0.1` / `localhost` / `::1`，拒绝任何非回环主机。
  - 面板关闭即取消非必要流式订阅（停止内存与节点组更新流；开启菜单栏网速时维持轻量节流状态流）。
- **已否定的路线**：
  - 不使用 **GPUI**、**Electron / Tauri**，不 Fork **Hopiris**（仅借鉴其 3s 滑动平均网速、Keychain 存密钥、关面板停流等工程经验）
  - 不再兼容旧 Clash API（`127.0.0.1:20123`）

---

## 四、已锁定的 UI 视觉与功能设计（Direction B · 精密仪表盘精修版）

### 4.1 菜单栏与浮动面板
- **菜单栏图标**：16×16 模板图标三态区分（运行中实心六边形 / 已停止空心斜线六边形 / 异常断开空心警告态），有新稳定版核心时按设置显示克制的静态蓝点；右侧固定宽度等宽双行网速（`↑` / `↓`，`< 1 KB/s` 空闲可隐藏）。
- **左键主面板（336pt 浮动 `NSPanel`）**：
  1. **状态与异常/更新条**：断开时展示红色错误横幅与「重连」按钮；检测到新稳定版时展示克制更新提示条（`vX → vY`，Phase 1 打开 Release Notes，Phase 2 触发安全更新）。
  2. **核心顶栏**：`SING-BOX CORE` 标识、运行态圆点与版本号、电源切换按钮（Phase 1 提示依赖 Phase 2 守护服务或触发重连）及 `ROUTING` 三段模式切换（规则 / 全局 / 直连）。
  3. **三列实时遥测 + 双通道波形**：等宽展示 `DOWNLOAD`（翠绿）/ `UPLOAD`（靛蓝）/ `MEMORY`（天蓝），下方配合 SwiftUI `Canvas` 双通道实时上下行曲线及本次会话流量 / 订阅配额条。
  4. **可折叠节点组**：置顶节点组排前，展开显示节点列表、内联延迟进度条与分色 `ms` 数值，支持分组 `PING` 测速与两步切换节点。
  5. **紧凑底栏**：回环地址指示（`127.0.0.1:20124`）、`Dashboard ↗`、`Proxy Env` 复制按钮与设置入口 `⚙`。
- **右键原生 `NSMenu`**：状态头（`sing-box vX.Y.Z · 运行中 · XX.X MB`）、服务启停项（Phase 1 标明 Phase 2 启用）、检查/更新核心、路由模式切换、打开官方 Dashboard、复制终端代理环境变量、设置（`⌘,`）、退出（`⌘Q`）。

### 4.2 独立 4-Tab 设置窗口（580pt）
1. **通用**：登录时自动启动（真实 `SMAppService.mainApp`）、开机自动启动 `sing-box` 后台服务（Phase 2）、菜单栏显示实时网速 / 空闲自动隐藏、置顶节点组配置。
2. **连接与密钥**：`sing-box` 官方 API 地址（默认 `http://127.0.0.1:20124`，强制回环校验）、Keychain Bearer 密钥录入与状态标识、`测试连接`、终端代理环境变量模板。
3. **核心与更新**：当前与最新稳定版对比（定期查 `SagerNet/sing-box` GitHub Releases）、检查频率（每日 / 每周 / 手动）、菜单栏更新蓝点开关、以及 **Rule-Set 健康检查卡片**（只读解析配置中的 `route.rule_set` 条目、`type`/`format`/`update_interval` 与 `experimental.cache_file` / `cache.db` 修改时间；Phase 2 扩展带备份强制刷新）。
4. **订阅流量**：Phase 3 订阅地址与 Token（Keychain）配置入口及余量预览。

---

## 五、分阶段开发路线

```mermaid
flowchart LR
  P0["Phase 0: UI 与协议定稿（已完成）"] --> P1["Phase 1: 原生 gRPC-Web 仪表盘原型（已完成）"]
  P1 --> P2["Phase 2: 裸核 LaunchDaemon 与安全启停/更新（已完成）"]
  P2 --> P3["Phase 3: 互斥接管、订阅余量与双机部署（已完成）"]
```

### Phase 0：UI 设计与协议定稿（已完成）
- 锁定 **Direction B（精密仪表盘精修版）**、4-Tab 独立设置窗、`NSPanel` 毛玻璃方案。
- 锁定彻底放弃 Clash API，切换 `sing-box 1.14` 原生 `type: "api"`（`127.0.0.1:20124` gRPC-Web）。
- 锁定实时内存监控、核心版本检查、Rule-Set 只读健康检查与 `SMAppService.mainApp` 登录自启。

### Phase 1：零第三方依赖 SwiftPM 原生原型（已完成）
- **目标**：不动现有运行中的 `sing-box` / `GUI.for.SingBox`，直连 `http://127.0.0.1:20124` 原生 gRPC-Web API 验证完整交互与稳定性。
- **交付范围**：
  - `SingBoxCore` 可测库：Protobuf 线编解码 + gRPC-Web 帧解析、回环校验、`StartedService` 客户端、3s `SpeedSmoother`、`KeychainStore`、`CoreUpdateChecker`、只读 `RuleSetInspector`、`AppSettings`
  - `SingBoxMenuBar` 应用：三态菜单栏图标与网速、Direction B 浮动 `NSPanel`、原生右键 `NSMenu`、4-Tab 独立设置窗口（含真实 `SMAppService.mainApp` 登录项）
  - `SingBoxCoreTests` 单元测试与 `scripts/package-app.sh` 本地 `.app` 打包签名脚本

### Phase 2：`sing-box` 裸核 `LaunchDaemon` 迁移、安全启停与热更新（已完成）
- **目标**：摆脱 `GUI.for.SingBox`，由系统级后台服务托管 `sing-box`，菜单栏应用可安全启停、一键升级核心与强制刷新规则集。
- **关键架构约束（ad-hoc 签名注意）**：
  - 本机无付费 Apple Developer ID 签名，ad-hoc 签名应用无法使用 `SMAppService.daemon` 注册特权守护进程。
  - 因此 Phase 2 采用独立安装的受控本地 `LaunchDaemon` + **Unix Domain Socket 控制封装**（socket 权限 `600`，`LOCAL_PEERCRED` UID 校验，plist 显式声明 `WorkingDirectory`，**严禁明文免密 `sudoers`**）提供最小化控制命令（start / stop / restart / status / safe-upgrade / refresh-ruleset）。
- **4 步安全核心更新流程**：下载目标架构包并校验 SHA256 → 备份当前 `sing-box` 二进制 → 用新二进制执行 `sing-box check` 校验现网配置 → 原子替换并重启服务（任一步失败自动回滚）。
- **Rule-Set 强制刷新**：先停核对 `cache.db` 做带时间戳一致性备份，再清理远程规则集缓存并触发受控重载（失败原子恢复）。

### Phase 3：互斥接管切换、订阅流量余量与双机部署套件（已完成）
- **TUN ↔ 系统代理互斥切换**：不修改源 `config.json`，按需派生去 TUN 配置至 `.runtime/active-config.json`（`0700`/`0600`），通过 `networksetup` 同步开关系统 HTTP/HTTPS/SOCKS 代理及标准绕过列表；`stopCore`、`shutdown`、切回 TUN 及 `uninstall-daemon.sh` 均无条件清除系统代理杜绝断网黑洞。
- **订阅流量余量**：支持 `Subscription-Userinfo` 响应头与常见 JSON 用量接口，Keychain 安全存储订阅 Token；接口不支持时诚实回退展示本次会话流量。
- **MacBook Air 离线打包与一键初始化**：`scripts/package-app.sh` 内置安装/迁移/卸载脚本并支持 `--bundle-core` 与 `--dmg` 打包；应用内提供严格单引号转义的一键管理员授权初始化向导。
- **双机私有 Git 配置同步**：设置页可选绑定本地 `sing-box-config` 仓库，支持状态检测、`git pull --ff-only` 安全拉取及 `sing-box check` 校验后推送。

---

## 六、工程与安全红线

1. **禁止双核心冲突**：任何时刻本机只能运行 **1 个** `sing-box` TUN 核心进程；切换或调试前必须确认旧进程已彻底退出。
2. **改动前必备份、生效前必校验**：修改 `config.json`、`cache.db` 或 `launchd plist` 前必须保留带时间戳备份，配置变更后必须通过 `sing-box check` 校验。
3. **API 与密钥安全**：
   - 官方 API 仅允许监听与连接回环地址（`127.0.0.1` / `localhost` / `::1`），客户端强制拦截非回环主机，严禁暴露 `0.0.0.0`。
   - 任何 API 密钥、订阅 Token 均存入 macOS Keychain（`com.harder.sing-box-menubar`）或权限 `600` 的本机文件，**严禁写入 Git 仓库、源码或日志**。
4. **保留回退手段**：在 Phase 2 稳定运行至少数天并经 Harder 确认前，**严禁卸载 `GUI.for.SingBox`**。
5. **权限最小化**：网页面板只负责观察与切节点，不具备启停系统服务权限；Phase 1 绝不写入 `config.json` 或触碰运行中进程。
