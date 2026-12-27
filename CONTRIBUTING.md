# 贡献指南 / Contributing

感谢你考虑为 SingBoxMenuBar 做贡献！欢迎任何形式的参与：报 Bug、提功能建议、
完善文档（包括脱敏的多端配置模板）或直接发 Pull Request。

## 开发环境与基线

- **系统**：macOS 14+（Sonoma），Apple Silicon（arm64）为主要目标平台，Intel 可自行构建验证。
- **工具链**：本机只要装了 **Command Line Tools** 即可开发 —— 无需完整 Xcode。
  工程是纯 **SwiftPM**（`Package.swift`），不存在 `.xcodeproj`，不要引入它。
- **零第三方 SwiftPM 依赖**：只使用 Apple 系统框架
  （`Foundation` / `AppKit` / `SwiftUI` / `Security` / `ServiceManagement` / `Combine`）。
  新增依赖前请先在 Issue 里讨论；默认不接受。

## 快速开始

```bash
git clone https://github.com/pharder56k/sing-box-menubar-app.git
cd sing-box-menubar-app
swift build          # 调试构建
swift test           # 单元测试（Swift Testing，@Test / #expect）
swift build -c release
./scripts/package-app.sh                  # 组装 dist/SingBoxMenuBar.app（ad-hoc 签名）
./scripts/package-app.sh --bundle-core /path/to/sing-box --dmg   # 内置核心 + DMG（完全离线装机）
```

## 架构要点（贡献者必读）

1. **三目标结构**
   - `SingBoxCore`：纯逻辑库（Protobuf 线编码、gRPC-Web 客户端、Keychain、更新事务、
     系统代理、TUN DNS 管理、订阅配额、配置同步等），可被测试覆盖。
   - `SingBoxMenuBar`：AppKit + SwiftUI 外壳（`NSStatusItem` / 非激活浮动 `NSPanel` / 设置窗口）。
   - `SingBoxHelper`：以 root 运行的独立守护进程，通过 Unix Domain Socket（权限 `0600`，
     `LOCAL_PEERCRED` 校验 UID）接受启停核心、替换二进制等特权命令。**UI 层永不直接执行
     `sudo`/`launchctl`**，特权操作一律走 Helper 协议。
2. **通信协议已锁定**：直连 sing-box 1.14 原生 `type: "api"` 服务
   （`http://127.0.0.1:20124`，单一 Keychain Bearer 密钥，gRPC-Web 帧 + 手写 Protobuf）。
   不要再接入旧 Clash API（`127.0.0.1:20123`，Zashboard 3.23.0+ 已放弃 sing-box）。
   官方 Dashboard 地址固定派生为 `{apiBase}/dashboard/`。
3. **SwiftUI / CLT 避坑**：CLT 环境下用 `@Observable` 状态类时，子视图需通过
   `@Bindable` 传入才能绑定，不要在模型类上堆 `@State`/`@StateObject` 混用；
   `NSHostingView.sizingOptions = []` 避免面板高度被内容撑爆。
4. **性能纪律**：面板关闭时立即取消非必要流式订阅（内存/节点组订阅暂停，
   仅在开启菜单栏网速时维持轻量节流状态流）；8GB MacBook Air 上应保持低内存占用。

## 五条安全红线（任何 PR 不得违反）

1. **禁止双核心冲突**：任何时刻本机只能运行 1 个 `sing-box` TUN 核心进程；
   切换/调试前必须确认旧进程已彻底退出。
2. **改前必备份、生效前必校验**：修改 `config.json`、`cache.db`、`launchd plist` 前必须留
   带时间戳备份；配置改动必须通过 `sing-box check` 校验；脚本改动走「备份 → 校验 → 原子替换」。
3. **API 与密钥安全**：官方 API 仅允许回环地址（`127.0.0.1` / `localhost` / `::1`），
   客户端强制拒绝非回环主机，严禁监听 `0.0.0.0`。任何 API 密钥、订阅 Token、节点凭据
   只存 macOS Keychain 或权限 `0600` 的本机文件，**严禁写入 Git 仓库、源码或日志**。
4. **保留回退手段**：未经确认不得建议卸载已有的 GUI.for.SingBox 等旧客户端；
   守护进程的启停/升级必须可回滚（备份旧二进制 + 失败自动恢复）。
5. **权限最小化**：面板只是观察与切节点，不具备启停系统服务的权限；
   所有特权操作经 `SingBoxHelper` 的受控协议，严禁明文免密 `sudoers`。

## 提交流程

1. Fork 后从 `main` 切功能分支，改动保持小而聚焦（一个 PR 只做一件事）。
2. 提交前自检：`swift build && swift test` 全绿；改了 UI 请附深/浅双模式截图
   （**截图必须用演示数据，严禁截真实节点名/订阅信息**，可用 `US-West-01` 等示例名）。
3. 全仓隐私自检：不要提交 `/Users/<你的用户名>` 硬编码路径、个人域名/IP、真实节点名；
   示例路径请用 `$HOME` 或占位符。
4. Commit 信息建议使用 Conventional Commits（`feat:` / `fix:` / `docs:` / `chore(release):`）。

## 发版（维护者）

```bash
./scripts/release.sh <新版本号>   # 构建、测试、打包、打 tag、发 GitHub Release（需 gh 已登录）
./scripts/render-homebrew-cask.sh <版本> dist/SingBoxMenuBar-<版本>.dmg   # 刷新 Homebrew Cask 草案
```

发版后更新 `packaging/homebrew/Casks/sing-box-menubar.rb` 的 `version` / `sha256` 并推送到
`pharder56k/homebrew-tap` 仓库。
