import AppKit
import SingBoxCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @Bindable var draft: SettingsDraftModel

    var body: some View {
        VStack(spacing: 0) {
            // Native-feeling 4-tab toolbar strip
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    let active = draft.selectedTab == tab
                    Button {
                        draft.selectedTab = tab
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 16, weight: active ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                        }
                        .frame(width: 108, height: 46)
                        .background(
                            active ? Color.accentColor.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch draft.selectedTab {
                    case .general:
                        generalTab
                    case .connection:
                        connectionTab
                    case .core:
                        coreAndUpdatesTab
                    case .subscription:
                        subscriptionTab
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 580, height: 490)
        .onAppear {
            draft.sync(from: appState)
        }
    }

    // MARK: - Tab 1: 通用

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "启动与守护服务") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        "登录 macOS 时自动启动 SingBoxMenuBar",
                        isOn: Binding(
                            get: { appState.loginItemEnabled },
                            set: { appState.setLoginItemEnabled($0) }
                        )
                    )
                    if let note = appState.loginItemStatusMessage {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("sing-box 裸核系统服务（LaunchDaemon）")
                                    .font(.system(size: 12, weight: .medium))
                                daemonStatusBadge
                            }
                            if appState.helperInstalled, let status = appState.helperStatus {
                                Text("Helper v\(status.helperVersion) · Socket: \(appState.helperClient.socketPath)"
                                     + (status.pid.map { " · PID \($0)" } ?? " · 核心未运行"))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("未检测到本机守护服务 Socket。运行 sudo ./scripts/install-daemon.sh 即可安装 LaunchDaemon（0600 权限 + UID 校验，无免密 sudoers）。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("刷新状态") {
                            Task { await appState.refreshHelperStatus() }
                        }
                        .controlSize(.small)
                    }

                    if !appState.externalConflictPIDs.isEmpty {
                        Text("注意：检测到外部 sing-box 进程（PID \(appState.externalConflictPIDs.map(String.init).joined(separator: ", "))），切到独立守护前需先退出 GUI.for.SingBox。")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                }
            }

            settingsCard(title: "菜单栏显示") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        "在菜单栏显示实时上下行网速（3 秒滑动平均）",
                        isOn: Binding(
                            get: { appState.showMenuBarSpeed },
                            set: { appState.updateShowMenuBarSpeed($0) }
                        )
                    )
                    Toggle(
                        "空闲时自动隐藏网速（上下行均低于 1 KB/s）",
                        isOn: Binding(
                            get: { appState.hideIdleSpeed },
                            set: { appState.updateHideIdleSpeed($0) }
                        )
                    )
                    .disabled(!appState.showMenuBarSpeed)
                }
            }

            settingsCard(title: "置顶节点组") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("置顶的节点组会在主面板顶部优先显示。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    if !appState.groups.isEmpty {
                        FlowChipsView(items: appState.groups.map(\.tag)) { tag in
                            let pinned = appState.pinnedGroupTags.contains(tag)
                            Button {
                                appState.togglePinnedGroup(tag)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: pinned ? "pin.fill" : "pin")
                                        .font(.system(size: 10))
                                    Text(tag)
                                        .font(.system(size: 11.5))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    pinned ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(pinned ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    } else if !appState.pinnedGroupTags.isEmpty {
                        FlowChipsView(items: appState.pinnedGroupTags) { tag in
                            Button {
                                appState.togglePinnedGroup(tag)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tag).font(.system(size: 11.5))
                                    Image(systemName: "xmark").font(.system(size: 9))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("手动添加节点组名称（如 Proxy）", text: $draft.manualPinnedTag)
                            .textFieldStyle(.roundedBorder)
                        Button("添加") {
                            let trimmed = draft.manualPinnedTag.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty && !appState.pinnedGroupTags.contains(trimmed) {
                                appState.togglePinnedGroup(trimmed)
                            }
                            draft.manualPinnedTag = ""
                        }
                        .disabled(draft.manualPinnedTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: 连接与密钥

    private var connectionTab: some View {
        let isValidLoopback = LoopbackURLValidator.isLoopback(draft.draftAPIURL)

        return VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "sing-box 1.14 原生 API（gRPC-Web）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("http://127.0.0.1:20124", text: $draft.draftAPIURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                        Button("保存并重连") {
                            appState.updateAPIBaseURL(draft.draftAPIURL)
                            appState.reconnect()
                        }
                        .disabled(!isValidLoopback)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isValidLoopback ? "checkmark.shield.fill" : "xmark.shield.fill")
                            .foregroundStyle(isValidLoopback ? .green : .red)
                            .font(.system(size: 11))
                        Text(isValidLoopback
                             ? "已通过回环校验 · 官方 Dashboard：\(LoopbackURLValidator.dashboardURL(from: draft.draftAPIURL)?.absoluteString ?? "—")"
                             : "安全拦截：仅允许 127.0.0.1 / localhost / ::1 回环地址")
                            .font(.system(size: 11))
                            .foregroundStyle(isValidLoopback ? Color.secondary : Color.red)
                    }
                }
            }

            settingsCard(title: "API Bearer 密钥（macOS Keychain）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("状态：")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Text(appState.hasStoredAPISecret ? "已加密存储于系统钥匙串" : "未设置（如服务端未启用 secret 可留空）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(appState.hasStoredAPISecret ? Color.green : Color.secondary)
                        Spacer()
                        Text("Keychain: \(KeychainStore.defaultService)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 8) {
                        SecureField("输入新的 Bearer 密钥（不会回显明文）", text: $draft.draftSecret)
                            .textFieldStyle(.roundedBorder)

                        Button("存入 Keychain") {
                            do {
                                try appState.saveAPISecret(draft.draftSecret)
                                draft.draftSecret = ""
                                draft.secretFeedback = "已安全写入 macOS Keychain"
                                appState.reconnect()
                            } catch {
                                draft.secretFeedback = error.localizedDescription
                            }
                        }
                        .disabled(draft.draftSecret.isEmpty)

                        Button("清除", role: .destructive) {
                            do {
                                try appState.clearAPISecret()
                                draft.secretFeedback = "已从 Keychain 移除密钥"
                                appState.reconnect()
                            } catch {
                                draft.secretFeedback = error.localizedDescription
                            }
                        }
                        .disabled(!appState.hasStoredAPISecret)
                    }

                    if let secretFeedback = draft.secretFeedback {
                        Text(secretFeedback)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    HStack(spacing: 10) {
                        Button {
                            draft.isTestingConnection = true
                            draft.connectionTestStatus = nil
                            let urlToTest = draft.draftAPIURL
                            let tempSecret = draft.draftSecret.isEmpty ? nil : draft.draftSecret
                            Task {
                                let result = await appState.testConnection(urlString: urlToTest, overrideSecret: tempSecret)
                                draft.connectionTestStatus = result
                                draft.isTestingConnection = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if draft.isTestingConnection {
                                    ProgressView().controlSize(.small)
                                }
                                Text("测试连接")
                            }
                        }
                        .disabled(!isValidLoopback || draft.isTestingConnection)

                        if let status = draft.connectionTestStatus {
                            Text(status.message)
                                .font(.system(size: 11))
                                .foregroundStyle(status.success ? Color.green : Color.red)
                                .lineLimit(2)
                        }
                    }
                }
            }

            settingsCard(title: "终端代理环境变量模板（Proxy Env）") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("export https_proxy=...", text: $draft.draftProxyEnv)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    HStack {
                        Text("点击主面板或右键菜单中的 Proxy Env 将复制此命令。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("保存模板") {
                            appState.updateProxyEnvTemplate(draft.draftProxyEnv)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 核心与更新

    private var coreAndUpdatesTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            if appState.needsEnvironmentSetup {
                settingsCard(title: "一键初始化本机托管环境") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("检测到本机尚未初始化 sing-box 托管环境（未安装 LaunchDaemon 或缺少托管核心）。选择一份现有 config.json 即可自动生成独立 0600 配置、写入 Keychain 密钥并安装守护服务。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button {
                                Task { await appState.runOneClickSetupWizard() }
                            } label: {
                                HStack(spacing: 6) {
                                    if appState.isRunningSetupWizard {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                            if let fb = appState.setupWizardFeedback {
                                Text(fb)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.green)
                            } else if let err = appState.setupWizardError {
                                Text(err)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }

            settingsCard(title: "sing-box 核心版本与更新检查") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前运行版本：v\(appState.coreVersion)")
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            if let latest = appState.latestRelease {
                                Text("GitHub 最新稳定版：\(latest.tagName)" + (appState.hasCoreUpdate ? "（可更新）" : "（已是最新）"))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(appState.hasCoreUpdate ? Color.accentColor : Color.secondary)
                            } else {
                                Text("GitHub 最新稳定版：尚未检查")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            Task { await appState.checkCoreUpdate(force: true) }
                        } label: {
                            Text(appState.isCheckingUpdates ? "检查中…" : "立即检查")
                        }
                        .disabled(appState.isCheckingUpdates)

                        Button("Release Notes ↗") {
                            appState.openLatestReleaseNotes()
                        }
                    }

                    if let err = appState.updateCheckError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }

                    Divider()

                    HStack {
                        Text("自动检查频率")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.updateCheckFrequency },
                            set: { appState.updateCheckFrequency($0) }
                        )) {
                            ForEach(UpdateCheckFrequency.allCases) { freq in
                                Text(freq.displayName).tag(freq)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }

                    Toggle(
                        "有新稳定版时在菜单栏图标显示静态蓝点",
                        isOn: Binding(
                            get: { appState.showUpdateBadge },
                            set: { appState.updateShowUpdateBadge($0) }
                        )
                    )

                    HStack(spacing: 8) {
                        Button {
                            Task { await appState.performCoreUpdate(targetVersion: appState.latestRelease?.tagName) }
                        } label: {
                            HStack(spacing: 5) {
                                if appState.isDaemonBusy {
                                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                                }
                                Text(appState.hasCoreUpdate ? "一键更新至 \(appState.latestRelease?.tagName ?? "最新版")" : "一键更新（拉取最新稳定版）")
                            }
                        }
                        .disabled(!appState.helperInstalled || appState.isDaemonBusy)

                        Button {
                            Task { await appState.performCoreRollback() }
                        } label: {
                            if let backupVer = appState.helperStatus?.backupVersion {
                                Text("回滚旧版 (v\(backupVer))")
                            } else {
                                Text("回滚旧版（无备份）")
                            }
                        }
                        .disabled(!appState.helperInstalled || appState.helperStatus?.backupVersion == nil || appState.isDaemonBusy)

                        Spacer()
                    }

                    if appState.isDaemonBusy, let label = appState.daemonOperationLabel {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(label)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    } else if let feedback = appState.daemonFeedbackMessage {
                        Text(feedback)
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    } else if let daemonErr = appState.daemonErrorMessage {
                        Text(daemonErr)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }

                    if !appState.coreUpdateSteps.isEmpty {
                        Text("最近步骤：" + appState.coreUpdateSteps.joined(separator: " → "))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if !appState.helperInstalled {
                        Text("安装本地守护服务（sudo ./scripts/install-daemon.sh）后将启用 4 步安全更新（SHA256 校验 → 备份旧核 → sing-box check → 原子替换重启 + 失败回滚）。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            settingsCard(title: "Rule-Set 规则集与 cache.db 健康状态（只读）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        TextField("config.json 路径", text: Binding(
                            get: { appState.configPath },
                            set: { appState.updateConfigPath($0) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                        Button("选择…") {
                            chooseConfigFile()
                        }
                        Button("刷新") {
                            Task { await appState.refreshRuleSetInspection() }
                        }
                    }

                    if let report = appState.ruleSetReport {
                        HStack(spacing: 12) {
                            statPill("远程 .srs", value: "\(report.remoteCount)")
                            statPill("本地规则集", value: "\(report.localCount)")
                            statPill(
                                "cache.db",
                                value: report.cacheFile.exists
                                    ? (report.cacheFile.fileSizeBytes.map { SpeedSmoother.formatByteCount($0) } ?? "存在")
                                    : (report.cacheFile.enabled ? "未生成" : "未启用")
                            )
                            Spacer()
                            if let mod = report.cacheFile.lastModified {
                                Text("更新于 \(mod.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if report.entries.isEmpty {
                            Text("配置中未定义 route.rule_set 条目。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(report.entries.prefix(12)) { entry in
                                    HStack(spacing: 6) {
                                        Text(entry.tag)
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .lineLimit(1)
                                        Text(entry.type)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(
                                                (entry.isRemote ? Color.blue : Color.secondary).opacity(0.14),
                                                in: RoundedRectangle(cornerRadius: 3)
                                            )
                                        Text(entry.format)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if let interval = entry.updateInterval {
                                            Text("每 \(interval)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                if report.entries.count > 12 {
                                    Text("共 \(report.entries.count) 条规则集（显示前 12 条）")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                        }
                    } else if let err = appState.ruleSetError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Button {
                            Task { await appState.performRuleSetRefresh() }
                        } label: {
                            Text(appState.isDaemonBusy ? "执行中…" : "立即刷新规则集（带 cache.db 备份）")
                        }
                        .disabled(!appState.helperInstalled || appState.isDaemonBusy)

                        if !appState.helperInstalled {
                            Text("需先安装 LaunchDaemon")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }

            settingsCard(title: "配置同步（双机私有 Git 仓库）") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("可选绑定本机私有 sing-box-config Git 仓库（留空默认关闭），用于 Mac Studio 与 MacBook Air 安全同步规则配置。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        TextField("本地 Git 仓库路径（例如 ~/sing-box-config，留空禁用）", text: $draft.draftSyncRepoPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        Button("选择目录…") {
                            chooseSyncRepoDirectory()
                        }

                        Button("绑定") {
                            appState.updateConfigSyncRepoPath(draft.draftSyncRepoPath)
                        }
                        .disabled(draft.draftSyncRepoPath.trimmingCharacters(in: .whitespacesAndNewlines) == appState.configSyncRepoPath)

                        if !appState.configSyncRepoPath.isEmpty {
                            Button("清除", role: .destructive) {
                                draft.draftSyncRepoPath = ""
                                appState.updateConfigSyncRepoPath("")
                            }
                        }
                    }

                    if !appState.configSyncRepoPath.isEmpty {
                        if let syncStatus = appState.configSyncStatus {
                            HStack(spacing: 10) {
                                statPill("分支", value: syncStatus.branch)
                                statPill("工作区", value: syncStatus.isDirty ? "\(syncStatus.modifiedFileCount) 处修改" : "干净")
                                if syncStatus.hasUpstream {
                                    statPill("远端", value: "↑\(syncStatus.aheadCount) ↓\(syncStatus.behindCount)")
                                } else {
                                    statPill("远端", value: "未关联")
                                }
                                Spacer()
                            }

                            if let lastCommit = syncStatus.lastCommitSummary {
                                Text("最近提交：\(lastCommit)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                Task { await appState.refreshConfigSyncStatus(fetchRemote: true) }
                            } label: {
                                Text(appState.isConfigSyncBusy ? "检查中…" : "检查状态")
                            }
                            .disabled(appState.isConfigSyncBusy)

                            Button {
                                Task { await appState.pullConfigSyncRepo() }
                            } label: {
                                Text("安全拉取最新规则")
                            }
                            .disabled(appState.isConfigSyncBusy)

                            Button {
                                Task { await appState.validateAndPushConfigSyncRepo() }
                            } label: {
                                Text("校验并推送规则")
                            }
                            .disabled(appState.isConfigSyncBusy)

                            Spacer()
                        }
                    }

                    if let fb = appState.configSyncFeedback {
                        Text(fb)
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                            .lineLimit(2)
                    } else if let err = appState.configSyncError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                            .lineLimit(3)
                    }
                }
            }
        }
    }

    // MARK: - Tab 4: 订阅流量

    private var subscriptionTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "订阅流量余量查询") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("自动读取订阅源的 Subscription-Userinfo 响应头或标准 JSON 用量接口，在主面板展示已用 / 总量 / 到期天数；若订阅源不支持则诚实回退展示本次会话流量。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    TextField("订阅地址 URL（仅支持 http:// 或 https://）", text: $draft.draftSubURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))

                    HStack(spacing: 8) {
                        SecureField("订阅 Token（可选，加密存入 Keychain，永不回显）", text: $draft.draftSubToken)
                            .textFieldStyle(.roundedBorder)

                        Button("保存配置") {
                            appState.updateSubscriptionURL(draft.draftSubURL)
                            if !draft.draftSubToken.isEmpty {
                                do {
                                    try appState.saveSubscriptionToken(draft.draftSubToken)
                                    draft.draftSubToken = ""
                                    draft.subTokenFeedback = "订阅地址已保存，Token 已加密写入 macOS Keychain"
                                } catch {
                                    draft.subTokenFeedback = error.localizedDescription
                                }
                            } else {
                                draft.subTokenFeedback = "已保存订阅地址"
                            }
                        }

                        if appState.hasStoredSubscriptionToken {
                            Button("清除 Token", role: .destructive) {
                                try? appState.clearSubscriptionToken()
                                draft.subTokenFeedback = "已清除 Keychain 中的订阅 Token"
                            }
                        }
                    }

                    HStack {
                        Text("自动刷新频率")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.subscriptionRefreshFrequency },
                            set: { appState.updateSubscriptionRefreshFrequency($0) }
                        )) {
                            ForEach(SubscriptionRefreshFrequency.allCases) { freq in
                                Text(freq.displayName).tag(freq)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }

                    Divider()

                    HStack(spacing: 10) {
                        Button {
                            appState.updateSubscriptionURL(draft.draftSubURL)
                            if !draft.draftSubToken.isEmpty {
                                try? appState.saveSubscriptionToken(draft.draftSubToken)
                                draft.draftSubToken = ""
                            }
                            Task { await appState.refreshSubscriptionQuota(force: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if appState.isFetchingSubscriptionQuota {
                                    ProgressView().controlSize(.small)
                                }
                                Text(appState.isFetchingSubscriptionQuota ? "查询中…" : "立即查询")
                            }
                        }
                        .disabled(draft.draftSubURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isFetchingSubscriptionQuota)

                        if let fetched = appState.lastSubscriptionFetchDate {
                            Text("上次查询：\(fetched.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    subscriptionQuotaResultCard

                    if let subTokenFeedback = draft.subTokenFeedback {
                        Text(subTokenFeedback)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var subscriptionQuotaResultCard: some View {
        switch appState.subscriptionQuotaState {
        case .unconfigured:
            Text("当前未配置订阅地址，主面板将展示本次会话流量。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在查询订阅流量…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .available(let info):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    statPill("已用", value: SubscriptionQuotaInfo.formatGigabytes(info.usedBytes))
                    statPill("总量", value: SubscriptionQuotaInfo.formatGigabytes(info.totalBytes))
                    statPill("占比", value: "\(Int(round(info.usageRatio * 100)))%")
                    if let days = info.remainingDays() {
                        statPill("到期", value: days > 0 ? "剩余 \(days) 天" : "已到期")
                    }
                    Spacer()
                }
                Text("数据来源：\(info.source.displayName)" + (info.expireDate.map { " · 到期时间：\($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        case .unavailable(let reason):
            Text(reason)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.red)
        }
    }

    // MARK: - Helpers

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private var daemonStatusBadge: some View {
        let label: String
        let color: Color
        if appState.helperInstalled {
            if appState.helperStatus?.running == true {
                label = "已安装 · 运行中"
                color = .green
            } else {
                label = "已安装 · 已停止"
                color = .orange
            }
        } else {
            label = "未安装"
            color = .secondary
        }
        return Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private func phaseBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.16), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func statPill(_ title: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
    }

    private func chooseConfigFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择 sing-box config.json 文件或所在目录（仅只读解析）"
        if panel.runModal() == .OK, let url = panel.url {
            appState.updateConfigPath(url.path)
        }
    }

    private func chooseSyncRepoDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择本地私有 sing-box-config Git 仓库目录"
        if panel.runModal() == .OK, let url = panel.url {
            draft.draftSyncRepoPath = url.path
            appState.updateConfigSyncRepoPath(url.path)
        }
    }
}

/// Simple wrapping chips layout for pinned group toggles.
private struct FlowChipsView<ItemView: View>: View {
    let items: [String]
    @ViewBuilder let content: (String) -> ItemView

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                content(item)
            }
        }
    }
}
