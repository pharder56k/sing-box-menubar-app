import AppKit
import SingBoxCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @Bindable var draft: SettingsDraftModel

    private let installDaemonCommand = "sudo ./scripts/install-daemon.sh"

    private var downloadAccent: Color {
        isDark
            ? Color(red: 45.0 / 255.0, green: 212.0 / 255.0, blue: 191.0 / 255.0) // #2DD4BF
            : Color(red: 0.06, green: 0.72, blue: 0.51)
    }

    private var uploadAccent: Color {
        isDark
            ? Color(red: 129.0 / 255.0, green: 140.0 / 255.0, blue: 248.0 / 255.0) // #818CF8
            : Color(red: 0.39, green: 0.40, blue: 0.95)
    }

    private var isDark: Bool {
        appState.resolvedColorScheme == .dark
    }

    private var appUpdateButtonTitle: String {
        if appState.isAppUpdating {
            return appState.appUpdateProgressText ?? "更新中…"
        }
        return "立即更新"
    }

    private var windowSurfaceColor: Color {
        isDark
            ? Color(red: 17.0 / 255.0, green: 25.0 / 255.0, blue: 40.0 / 255.0) // #111928 Midnight Slate Navy
            : Color(nsColor: .windowBackgroundColor)
    }

    private var cardSurfaceColor: Color {
        isDark
            ? Color(red: 24.0 / 255.0, green: 35.0 / 255.0, blue: 56.0 / 255.0) // #182338
            : Color(nsColor: .controlBackgroundColor)
    }

    private var cardBorderColor: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 197.0 / 255.0, blue: 255.0 / 255.0).opacity(0.12) // #94C5FF @ 12%
            : Color.black.opacity(0.08)
    }

    private var hairlineColor: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(0.11)
            : Color.black.opacity(0.07)
    }

    private var nestedSurfaceColor: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(0.07)
            : Color.primary.opacity(0.03)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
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
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(windowSurfaceColor)
        .environment(\.colorScheme, appState.resolvedColorScheme)
    }

    // MARK: - Tab 1: 通用

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Section 1: 启动与守护服务
            groupedSection(title: "启动与守护服务") {
                VStack(alignment: .leading, spacing: 0) {
                    settingsToggleRow(
                        title: "登录 macOS 时自动启动 SingBoxMenuBar",
                        subtitle: appState.loginItemStatusMessage,
                        isOn: Binding(
                            get: { appState.loginItemEnabled },
                            set: { appState.setLoginItemEnabled($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    rowDivider

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("sing-box 裸核系统服务（LaunchDaemon）")
                                        .font(.system(size: 12.5, weight: .medium))
                                    daemonStatusBadge
                                }
                                if appState.helperInstalled, let status = appState.helperStatus {
                                    Text(
                                        "Helper v\(status.helperVersion) · Socket: \(appState.helperClient.socketPath)"
                                            + (status.pid.map { " · PID \($0)" } ?? " · 核心未运行")
                                    )
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(appState.helperClient.socketPath)
                                } else {
                                    Text("未检测到本机守护服务 Socket。支持一键初始化或手动运行安装脚本（0600 权限 + UID 校验，无免密 sudoers）。")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("刷新状态") {
                                Task { await appState.refreshHelperStatus() }
                            }
                            .controlSize(.small)
                        }

                        if appState.helperInstalled {
                            HStack(spacing: 8) {
                                Button("启动") {
                                    Task { await appState.startCoreService() }
                                }
                                .controlSize(.small)
                                .disabled(appState.isCoreEffectivelyRunning || appState.isDaemonBusy)

                                Button("停止") {
                                    Task { await appState.stopCoreService() }
                                }
                                .controlSize(.small)
                                .disabled(!appState.isCoreEffectivelyRunning || appState.isDaemonBusy)

                                Button("重启") {
                                    Task { await appState.restartCoreService() }
                                }
                                .controlSize(.small)
                                .disabled(appState.isDaemonBusy)

                                Spacer()

                                if appState.isDaemonBusy {
                                    HStack(spacing: 5) {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                            .frame(width: 12, height: 12)
                                        Text("执行中…")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Button {
                                    Task { await appState.runOneClickSetupWizard() }
                                } label: {
                                    HStack(spacing: 5) {
                                        if appState.isRunningSetupWizard {
                                            ProgressView()
                                                .controlSize(.mini)
                                                .scaleEffect(0.75)
                                                .frame(width: 12, height: 12)
                                        }
                                        Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                                HStack(spacing: 6) {
                                    Text(installDaemonCommand)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Button {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(installDaemonCommand, forType: .string)
                                        draft.copiedInstallCommand = true
                                    } label: {
                                        Image(systemName: draft.copiedInstallCommand ? "checkmark" : "doc.on.doc")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(draft.copiedInstallCommand ? Color.green : Color.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .focusEffectDisabled()
                                    .help("复制安装命令")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                                Spacer(minLength: 0)
                            }
                        }

                        if appState.helperNeedsUpgrade, let outdated = appState.outdatedHelperVersionLabel {
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                                Text("守护服务 v\(outdated) 过旧，升级后才能自动安装应用更新。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Button {
                                    Task { await appState.upgradeHelperIfNeeded() }
                                } label: {
                                    HStack(spacing: 5) {
                                        if appState.isUpgradingHelper {
                                            ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                        }
                                        Text(appState.isUpgradingHelper ? "正在升级守护服务…" : "升级守护服务（需一次管理员授权）")
                                    }
                                }
                                .controlSize(.small)
                                .disabled(appState.isUpgradingHelper || appState.isDaemonBusy || appState.isRunningSetupWizard)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else if let helperFeedback = appState.helperUpgradeFeedback {
                            inlineFeedbackRow(success: true, text: helperFeedback)
                        } else if let helperErr = appState.helperUpgradeError {
                            inlineFeedbackRow(success: false, text: helperErr)
                        }

                        if !appState.externalConflictPIDs.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                                Text("检测到外部 sing-box 进程（PID \(appState.externalConflictPIDs.map(String.init).joined(separator: ", "))），切到独立守护前需先退出 GUI.for.SingBox。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if appState.helperInstalled {
                        rowDivider
                        settingsToggleRow(
                            title: "LaunchDaemon 开机自启偏好",
                            subtitle: "由系统 plist RunAtLoad 控制，记录此机期望开机行为",
                            isOn: Binding(
                                get: { appState.phase2DaemonAutostart },
                                set: { appState.updatePhase2DaemonAutostart($0) }
                            )
                        )
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
            }

            // Section 2: 显示与外观 (Appearance Mode + Constant-Width Menu Bar Speed)
            groupedSection(title: "显示与外观") {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text("外观模式")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.primary)
                            Text("仅作用于主面板、设置窗口与右键菜单，菜单栏图标始终自适应系统菜单栏")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Picker("", selection: Binding(
                            get: { appState.appearanceMode },
                            set: { appState.updateAppearanceMode($0) }
                        )) {
                            ForEach(AppearanceMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 216)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    rowDivider

                    settingsToggleRow(
                        title: "在菜单栏显示实时网速",
                        subtitle: "开启后以固定宽度双列显示 ↑/↓ 实时速率（3 秒滑动平均，无跳动）；关闭则仅显示图标",
                        isOn: Binding(
                            get: { appState.showMenuBarSpeed },
                            set: { appState.updateShowMenuBarSpeed($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }

            // Section 3: 节点组排序与显示 (Native Single-Column Manager)
            groupedSection(
                title: "节点组排序与显示",
                headerTrailing: {
                    HStack(spacing: 8) {
                        Button("恢复智能排序") {
                            appState.resetGroupOrderToSmartDefault()
                        }
                        .controlSize(.small)
                        .disabled(appState.groupOrder.isEmpty)

                        Button("全部显示") {
                            appState.showAllGroups()
                        }
                        .controlSize(.small)
                        .disabled(appState.hiddenGroupTags.isEmpty)
                    }
                }
            ) {
                let allGroups = appState.manageableGroups
                if allGroups.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up.slash")
                            .font(.system(size: 14))
                            .foregroundStyle(.tertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(appState.connectionState.isConnected ? "尚未加载节点组列表" : "未连接到 sing-box API")
                                .font(.system(size: 12, weight: .medium))
                            Text("连接后可在此拖拽或点击上下箭头调整顺序，并控制各节点组是否在主面板显示。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("立即加载") {
                            Task { await appState.refreshGroupsSnapshotIfNeeded(force: true) }
                        }
                        .controlSize(.small)
                        .disabled(!appState.connectionState.isConnected)
                    }
                    .padding(14)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(allGroups.enumerated()), id: \.element.id) { index, group in
                            groupManagementRow(group: group, index: index, totalCount: allGroups.count)
                            if index < allGroups.count - 1 {
                                rowDivider
                            }
                        }
                    }
                }
            }
        }
    }

    private func groupManagementRow(group: ProxyGroup, index: Int, totalCount: Int) -> some View {
        let isHidden = appState.isGroupHidden(group.tag)
        let isDropTarget = draft.dropTargetGroupTag == group.tag

        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14)

            Text(group.tag)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isHidden ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)

            groupCategoryBadge(group.categoryBadgeTitle, dimmed: isHidden)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    appState.moveGroup(at: index, direction: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focusEffectDisabled()
                .disabled(index == 0)
                .help("上移")

                Button {
                    appState.moveGroup(at: index, direction: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focusEffectDisabled()
                .disabled(index >= totalCount - 1)
                .help("下移")
            }

            Toggle(
                "",
                isOn: Binding(
                    get: { !appState.isGroupHidden(group.tag) },
                    set: { appState.setGroupHidden(group.tag, hidden: !$0) }
                )
            )
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .help(isHidden ? "在主面板中显示此节点组" : "在主面板中隐藏此节点组")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
        .background(isDropTarget ? Color.accentColor.opacity(0.11) : Color.clear)
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 1.5)
            }
        }
        .contentShape(Rectangle())
        .draggable(group.tag)
        .dropDestination(for: String.self) { items, _ in
            guard let sourceTag = items.first else { return false }
            appState.moveGroup(tag: sourceTag, toTag: group.tag)
            draft.dropTargetGroupTag = nil
            return true
        } isTargeted: { targeted in
            draft.dropTargetGroupTag = targeted
                ? group.tag
                : (draft.dropTargetGroupTag == group.tag ? nil : draft.dropTargetGroupTag)
        }
    }

    private func groupCategoryBadge(_ title: String, dimmed: Bool) -> some View {
        let tint: Color
        switch title {
        case "手选": tint = Color.accentColor
        case "自动": tint = downloadAccent
        default: tint = Color.secondary
        }
        return Text(title)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(dimmed ? 0.08 : (isDark ? 0.20 : 0.14)), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(dimmed ? Color.secondary : tint)
            .fixedSize()
    }

    // MARK: - Tab 2: 连接与密钥

    private var connectionTab: some View {
        let isValidLoopback = LoopbackURLValidator.isLoopback(draft.draftAPIURL)
        let trimmedDraftURL = draft.draftAPIURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDirtyURL = trimmedDraftURL != appState.apiBaseURLString
        let dashboardTarget = LoopbackURLValidator.dashboardURL(from: draft.draftAPIURL)

        return VStack(alignment: .leading, spacing: 18) {
            groupedSection(title: "sing-box 1.14 原生 API（gRPC-Web）") {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("API 地址（仅允许本机回环）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            TextField("http://127.0.0.1:20124", text: $draft.draftAPIURL)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .onChange(of: draft.draftAPIURL) { _, _ in
                                    draft.connectionTestStatus = nil
                                    draft.apiSaveFeedback = nil
                                }

                            Button("恢复默认") {
                                draft.draftAPIURL = AppSettings.defaultAPIBaseURL
                                draft.connectionTestStatus = nil
                                draft.apiSaveFeedback = nil
                            }
                            .controlSize(.small)
                            .disabled(trimmedDraftURL == AppSettings.defaultAPIBaseURL)

                            Button("保存并重连") {
                                appState.updateAPIBaseURL(draft.draftAPIURL)
                                appState.reconnect()
                                draft.apiSaveFeedback = "已保存并触发重连"
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!isValidLoopback || (!isDirtyURL && appState.connectionState.isConnected))
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isValidLoopback ? "checkmark.shield.fill" : "xmark.shield.fill")
                            .foregroundStyle(isValidLoopback ? .green : .red)
                            .font(.system(size: 11))
                        if isValidLoopback, let dashboardTarget {
                            Text("已通过回环校验 · 官方 Dashboard：")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Button {
                                NSWorkspace.shared.open(dashboardTarget)
                            } label: {
                                Text("\(dashboardTarget.absoluteString) ↗")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                                    .underline()
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .help("在默认浏览器中打开官方 Dashboard")
                        } else {
                            Text("安全拦截：仅允许 127.0.0.1 / localhost / ::1 回环地址")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }

                    if let apiFeedback = draft.apiSaveFeedback {
                        inlineFeedbackRow(success: true, text: apiFeedback)
                    }
                }
                .padding(14)
            }

            groupedSection(title: "API Bearer 密钥（macOS Keychain）") {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 8) {
                        Text("存储状态")
                            .font(.system(size: 12, weight: .medium))
                        keychainStatusBadge(stored: appState.hasStoredAPISecret)
                        Spacer()
                        Text("Keychain: \(KeychainStore.defaultService)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 8) {
                        SecureField("输入新的 Bearer 密钥（加密存入钥匙串，永不回显明文）", text: $draft.draftSecret)
                            .textFieldStyle(.roundedBorder)

                        Button("存入 Keychain") {
                            do {
                                try appState.saveAPISecret(draft.draftSecret)
                                draft.draftSecret = ""
                                draft.secretFeedback = "已安全写入 macOS Keychain 并重连"
                                appState.reconnect()
                            } catch {
                                draft.secretFeedback = error.localizedDescription
                            }
                        }
                        .controlSize(.small)
                        .disabled(draft.draftSecret.isEmpty)

                        Button("清除", role: .destructive) {
                            draft.showClearSecretConfirmation = true
                        }
                        .controlSize(.small)
                        .disabled(!appState.hasStoredAPISecret)
                    }
                    .confirmationDialog(
                        "确定从 macOS Keychain 删除 API Bearer 密钥？",
                        isPresented: $draft.showClearSecretConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button("确认删除密钥", role: .destructive) {
                            do {
                                try appState.clearAPISecret()
                                draft.secretFeedback = "已从 Keychain 移除 API 密钥"
                                appState.reconnect()
                            } catch {
                                draft.secretFeedback = error.localizedDescription
                            }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("删除后，若本机 sing-box API 启用了 secret 校验，将无法继续连接直到重新写入密钥。")
                    }

                    if let secretFeedback = draft.secretFeedback {
                        inlineFeedbackRow(success: true, text: secretFeedback)
                    }

                    rowDivider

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
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.75)
                                        .frame(width: 12, height: 12)
                                }
                                Text(draft.isTestingConnection ? "测试中…" : "测试连接")
                            }
                        }
                        .controlSize(.small)
                        .disabled(!isValidLoopback || draft.isTestingConnection)

                        if let status = draft.connectionTestStatus {
                            inlineFeedbackRow(success: status.success, text: status.message)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(14)
            }

            groupedSection(title: "终端代理环境变量模板（Proxy Env）") {
                VStack(alignment: .leading, spacing: 9) {
                    TextField("export https_proxy=...", text: $draft.draftProxyEnv, axis: .vertical)
                        .lineLimit(2...3)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onChange(of: draft.draftProxyEnv) { _, _ in
                            draft.proxyEnvFeedback = nil
                        }

                    HStack(spacing: 8) {
                        Text("点击主面板或右键菜单中的 Proxy Env 将复制此命令。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("复制测试") {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(draft.draftProxyEnv, forType: .string)
                            draft.proxyEnvFeedback = "已复制到剪贴板"
                        }
                        .controlSize(.small)
                        .disabled(draft.draftProxyEnv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("恢复默认") {
                            draft.draftProxyEnv = AppSettings.defaultProxyEnvTemplate
                            draft.proxyEnvFeedback = nil
                        }
                        .controlSize(.small)
                        .disabled(draft.draftProxyEnv == AppSettings.defaultProxyEnvTemplate)

                        Button("保存模板") {
                            appState.updateProxyEnvTemplate(draft.draftProxyEnv)
                            draft.proxyEnvFeedback = "模板已保存"
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(draft.draftProxyEnv == appState.proxyEnvTemplate)
                    }

                    if let proxyFeedback = draft.proxyEnvFeedback {
                        inlineFeedbackRow(success: true, text: proxyFeedback)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - Tab 3: 核心与更新

    private var coreAndUpdatesTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            if appState.needsEnvironmentSetup {
                groupedSection(title: "一键初始化本机托管环境") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("检测到本机尚未初始化 sing-box 托管环境（未安装 LaunchDaemon 或缺少托管核心）。选择一份现有 config.json 即可自动生成独立 0600 配置、写入 Keychain 密钥并安装守护服务。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button {
                                Task { await appState.runOneClickSetupWizard() }
                            } label: {
                                HStack(spacing: 6) {
                                    if appState.isRunningSetupWizard {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                            .frame(width: 12, height: 12)
                                    }
                                    Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                            if let fb = appState.setupWizardFeedback {
                                inlineFeedbackRow(success: true, text: fb)
                            } else if let err = appState.setupWizardError {
                                inlineFeedbackRow(success: false, text: err)
                            }
                        }
                    }
                    .padding(14)
                }
            }

            // Card 1: Core Update & Rollback
            groupedSection(title: "核心版本与安全更新") {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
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
                            .controlSize(.small)
                            .disabled(appState.isCheckingUpdates)

                            Button("Release Notes ↗") {
                                appState.openLatestReleaseNotes()
                            }
                            .controlSize(.small)
                        }

                        if let err = appState.updateCheckError {
                            inlineFeedbackRow(success: false, text: err)
                        }
                    }
                    .padding(14)

                    rowDivider

                    HStack {
                        Text("自动检查频率")
                            .font(.system(size: 12.5))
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
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    rowDivider

                    settingsToggleRow(
                        title: "有新稳定版时在菜单栏图标显示静态蓝点",
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.showUpdateBadge },
                            set: { appState.updateShowUpdateBadge($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    rowDivider

                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            if appState.hasCoreUpdate {
                                Button {
                                    Task { await appState.performCoreUpdate(targetVersion: appState.latestRelease?.tagName) }
                                } label: {
                                    HStack(spacing: 5) {
                                        if appState.isDaemonBusy {
                                            ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                        }
                                        Text("一键更新至 \(appState.latestRelease?.tagName ?? "最新版")")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(!appState.helperInstalled || appState.isDaemonBusy)
                            } else {
                                Button {
                                    Task { await appState.performCoreUpdate(targetVersion: appState.latestRelease?.tagName) }
                                } label: {
                                    HStack(spacing: 5) {
                                        if appState.isDaemonBusy {
                                            ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                        }
                                        Text("重装最新稳定版")
                                    }
                                }
                                .controlSize(.small)
                                .disabled(!appState.helperInstalled || appState.isDaemonBusy)
                            }

                            Button {
                                Task { await appState.performCoreRollback() }
                            } label: {
                                if let backupVer = appState.helperStatus?.backupVersion {
                                    Text("回滚旧版 (v\(backupVer))")
                                } else {
                                    Text("回滚旧版（无备份）")
                                }
                            }
                            .controlSize(.small)
                            .disabled(!appState.helperInstalled || appState.helperStatus?.backupVersion == nil || appState.isDaemonBusy)

                            Spacer()
                        }

                        if appState.isDaemonBusy, let label = appState.daemonOperationLabel {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                Text(label)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        } else if let feedback = appState.daemonFeedbackMessage {
                            inlineFeedbackRow(success: true, text: feedback)
                        } else if let daemonErr = appState.daemonErrorMessage {
                            inlineFeedbackRow(success: false, text: daemonErr)
                        }

                        if !appState.coreUpdateSteps.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("执行步骤")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(Array(appState.coreUpdateSteps.enumerated()), id: \.offset) { idx, step in
                                    Text("\(idx + 1). \(step)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }

                        if !appState.helperInstalled {
                            Text("安装本地守护服务后将启用 4 步安全更新（SHA256 校验 → 备份旧核 → sing-box check → 原子替换重启 + 失败回滚）。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                }
            }

            // Card 1.5: App Self-Update
            groupedSection(title: "应用更新") {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("当前版本：v\(appState.currentAppVersion)")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                if let latest = appState.latestAppUpdate {
                                    Text("最新版本：\(latest.tagName)" + (appState.hasAppUpdate ? "（可更新）" : "（已是最新）"))
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(appState.hasAppUpdate ? Color.accentColor : Color.secondary)
                                    if let published = latest.publishedAt {
                                        Text("发布时间：\(published.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Text(appState.appUpdateCheckState == .checking ? "最新版本：检查中…" : "最新版本：尚未检查")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button {
                                Task { await appState.checkAppUpdate(force: true) }
                            } label: {
                                Text(appState.appUpdateCheckState == .checking ? "检查中…" : "检查更新")
                            }
                            .controlSize(.small)
                            .disabled(appState.appUpdateCheckState == .checking)
                        }

                        if let latest = appState.latestAppUpdate, !latest.notes.isEmpty {
                            let preview = draft.showAllAppNotes
                                ? latest.notes
                                : String(latest.notes.prefix(400))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("更新说明")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(preview)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if latest.notes.count > 400 {
                                    Button(draft.showAllAppNotes ? "收起" : "展开全部更新说明") {
                                        draft.showAllAppNotes.toggle()
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10.5))
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .padding(14)

                    rowDivider

                    settingsToggleRow(
                        title: "自动检查应用更新",
                        subtitle: "启动后延迟约 5 秒静默检查一次，此后按核心更新频率节流（手动时仅手动）",
                        isOn: Binding(
                            get: { appState.appAutoCheckEnabled },
                            set: { appState.updateAppAutoCheckEnabled($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    rowDivider

                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            if appState.hasAppUpdate {
                                Button {
                                    Task { await appState.performAppUpdate() }
                                } label: {
                                    HStack(spacing: 5) {
                                        if appState.isAppUpdating {
                                            ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                        }
                                        Text(appUpdateButtonTitle)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(appState.isAppUpdating)
                            }

                            if let htmlURL = appState.latestAppUpdate?.htmlURL {
                                Button("Release Notes ↗") {
                                    NSWorkspace.shared.open(htmlURL)
                                }
                                .controlSize(.small)
                            }
                            Spacer(minLength: 0)
                        }

                        if appState.isAppUpdating, let progress = appState.appUpdateProgressText {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                                Text(progress)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        } else if let feedback = appState.appUpdateFeedback {
                            inlineFeedbackRow(success: true, text: feedback)
                        } else if let err = appState.appUpdateError {
                            inlineFeedbackRow(success: false, text: err)
                        }
                    }
                    .padding(14)
                }
            }

            // Card 2: Rule-Set Inspector & cache.db
            groupedSection(title: appState.helperInstalled ? "Rule-Set 规则集与 cache.db 状态" : "Rule-Set 规则集与 cache.db 状态（只读）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        TextField("config.json 路径", text: $draft.draftConfigPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit {
                                commitDraftConfigPath()
                            }

                        if draft.draftConfigPath.trimmingCharacters(in: .whitespacesAndNewlines) != appState.effectiveDisplayConfigPath {
                            Button("应用") {
                                commitDraftConfigPath()
                            }
                            .controlSize(.small)
                        }

                        Button("选择…") {
                            chooseConfigFile()
                        }
                        .controlSize(.small)

                        Button("刷新") {
                            commitDraftConfigPath()
                            Task { await appState.refreshRuleSetInspection() }
                        }
                        .controlSize(.small)
                    }

                    if let report = appState.ruleSetReport {
                        HStack(spacing: 8) {
                            statPill("远程 .srs", value: "\(report.remoteCount)")
                            statPill("本地规则集", value: "\(report.localCount)")
                            statPill(
                                "cache.db",
                                value: report.cacheFile.exists
                                    ? (report.cacheFile.fileSizeBytes.map { SpeedSmoother.formatByteCount($0) } ?? "存在")
                                    : (report.cacheFile.enabled ? "未生成" : "未启用")
                            )
                            .help("cache.db 路径：\(report.cacheFile.resolvedPath)")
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
                            let displayedEntries = draft.showAllRuleSets
                                ? report.entries
                                : Array(report.entries.prefix(12))

                            VStack(spacing: 0) {
                                ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { idx, entry in
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 1.5) {
                                            Text(entry.tag)
                                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                                .lineLimit(1)
                                            if let source = entry.sourceDisplay, !source.isEmpty {
                                                Text(source)
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundStyle(.tertiary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                        }
                                        Spacer(minLength: 6)
                                        Text(entry.type)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                (entry.isRemote ? Color.blue : Color.secondary).opacity(0.14),
                                                in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                            )
                                            .foregroundStyle(entry.isRemote ? Color.blue : Color.secondary)
                                        Text(entry.format)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, alignment: .trailing)
                                        Text(entry.updateInterval.map { "每 \($0)" } ?? "—")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 56, alignment: .trailing)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5.5)
                                    .help(entry.sourceDisplay ?? entry.tag)

                                    if idx < displayedEntries.count - 1 {
                                        rowDivider
                                    }
                                }
                            }
                            .background(nestedSurfaceColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))

                            if report.entries.count > 12 {
                                HStack {
                                    Text("共 \(report.entries.count) 条规则集")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button(draft.showAllRuleSets ? "收起至前 12 条" : "展开全部 \(report.entries.count) 条") {
                                        draft.showAllRuleSets.toggle()
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 11))
                                }
                            }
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
                        .controlSize(.small)
                        .disabled(!appState.helperInstalled || appState.isDaemonBusy)

                        if !appState.helperInstalled {
                            Text("需先安装 LaunchDaemon")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .padding(14)
            }

            // Card 3: Phase 3 Config Sync (Dual-Mac Private Git Repo)
            groupedSection(title: "配置同步（双机私有 Git 仓库）") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("可选绑定本机私有 sing-box-config Git 仓库（留空默认关闭），用于 Mac Studio 与 MacBook Air 安全同步规则配置。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        TextField("本地 Git 仓库路径（例如 ~/sing-box-config，留空禁用）", text: $draft.draftSyncRepoPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit {
                                appState.updateConfigSyncRepoPath(draft.draftSyncRepoPath)
                            }

                        Button("选择目录…") {
                            chooseSyncRepoDirectory()
                        }
                        .controlSize(.small)

                        Button("绑定") {
                            appState.updateConfigSyncRepoPath(draft.draftSyncRepoPath)
                        }
                        .controlSize(.small)
                        .disabled(draft.draftSyncRepoPath.trimmingCharacters(in: .whitespacesAndNewlines) == appState.configSyncRepoPath)

                        if !appState.configSyncRepoPath.isEmpty {
                            Button("清除", role: .destructive) {
                                draft.draftSyncRepoPath = ""
                                appState.updateConfigSyncRepoPath("")
                            }
                            .controlSize(.small)
                        }
                    }

                    if !appState.configSyncRepoPath.isEmpty {
                        if let syncStatus = appState.configSyncStatus {
                            HStack(spacing: 8) {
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
                                    .truncationMode(.tail)
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                Task { await appState.refreshConfigSyncStatus(fetchRemote: true) }
                            } label: {
                                Text(appState.isConfigSyncBusy ? "检查中…" : "检查状态")
                            }
                            .controlSize(.small)
                            .disabled(appState.isConfigSyncBusy)

                            Button {
                                Task { await appState.pullConfigSyncRepo() }
                            } label: {
                                Text("安全拉取最新规则")
                            }
                            .controlSize(.small)
                            .disabled(appState.isConfigSyncBusy)

                            Button {
                                Task { await appState.validateAndPushConfigSyncRepo() }
                            } label: {
                                Text("校验并推送规则")
                            }
                            .controlSize(.small)
                            .disabled(appState.isConfigSyncBusy)

                            Spacer()
                        }
                    }

                    if let fb = appState.configSyncFeedback {
                        inlineFeedbackRow(success: true, text: fb)
                    } else if let err = appState.configSyncError {
                        inlineFeedbackRow(success: false, text: err)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - Tab 4: 订阅流量

    private var subscriptionTab: some View {
        let trimmedNewURL = draft.draftNewSourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isValidNewURL = trimmedNewURL.isEmpty || SubscriptionQuotaService.validateSubscriptionURL(trimmedNewURL) != nil
        let canAddSource = !trimmedNewURL.isEmpty && isValidNewURL

        return VStack(alignment: .leading, spacing: 18) {
            groupedSection(
                title: "VPS / 订阅流量源（支持多源并行展示）",
                headerTrailing: {
                    Button {
                        Task { await appState.refreshSubscriptionQuota(force: true) }
                    } label: {
                        HStack(spacing: 5) {
                            if appState.isFetchingSubscriptionQuota {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.72)
                                    .frame(width: 11, height: 11)
                            }
                            Text(appState.isFetchingSubscriptionQuota ? "查询中…" : "立即全部查询")
                        }
                    }
                    .controlSize(.small)
                    .disabled(!appState.hasEnabledSubscriptionSources || appState.isFetchingSubscriptionQuota)
                }
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    if appState.subscriptionSources.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "chart.bar.doc.horizontal")
                                .font(.system(size: 14))
                                .foregroundStyle(.tertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("尚未配置 VPS 或订阅流量源")
                                    .font(.system(size: 12, weight: .medium))
                                Text("添加后优先通过 HEAD 仅读取 Subscription-Userinfo 响应头（零正文落盘），在主面板以紧凑双条展示。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                    } else {
                        ForEach(Array(appState.subscriptionSources.enumerated()), id: \.element.id) { index, source in
                            subscriptionSourceRow(source)
                            if index < appState.subscriptionSources.count - 1 {
                                rowDivider
                            }
                        }
                    }

                    rowDivider

                    // Inline add-source form
                    VStack(alignment: .leading, spacing: 8) {
                        Text("添加流量源")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            TextField("名称（如 圣何塞 / GCP 美西）", text: $draft.draftNewSourceName)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 156)

                            TextField("订阅地址 URL（http:// 或 https://）", text: $draft.draftNewSourceURL)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .onSubmit {
                                    if canAddSource {
                                        addDraftSubscriptionSource()
                                    }
                                }

                            Button("添加") {
                                addDraftSubscriptionSource()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!canAddSource)
                        }

                        if !isValidNewURL {
                            inlineFeedbackRow(success: false, text: "URL 格式无效：仅支持 http:// 或 https:// 完整地址")
                        }
                    }
                    .padding(14)

                    rowDivider

                    // Optional global Bearer token stored exclusively in Keychain
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("可选全局订阅 Token")
                                .font(.system(size: 12, weight: .medium))
                            keychainStatusBadge(stored: appState.hasStoredSubscriptionToken)
                            Spacer()
                            Text("Keychain: \(KeychainStore.defaultService)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }

                        HStack(spacing: 8) {
                            SecureField("可选 Bearer Token（加密存入 Keychain，永不回显）", text: $draft.draftSubToken)
                                .textFieldStyle(.roundedBorder)

                            Button("存入 Token") {
                                do {
                                    try appState.saveSubscriptionToken(draft.draftSubToken)
                                    draft.draftSubToken = ""
                                    draft.subTokenFeedback = "Token 已加密写入 macOS Keychain"
                                } catch {
                                    draft.subTokenFeedback = error.localizedDescription
                                }
                            }
                            .controlSize(.small)
                            .disabled(draft.draftSubToken.isEmpty)

                            if appState.hasStoredSubscriptionToken {
                                Button("清除 Token", role: .destructive) {
                                    try? appState.clearSubscriptionToken()
                                    draft.subTokenFeedback = "已清除 Keychain 中的订阅 Token"
                                }
                                .controlSize(.small)
                            }
                        }

                        if let subTokenFeedback = draft.subTokenFeedback {
                            inlineFeedbackRow(success: true, text: subTokenFeedback)
                        }
                    }
                    .padding(14)

                    rowDivider

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动刷新频率")
                                .font(.system(size: 12.5))
                            if let fetched = appState.lastSubscriptionFetchDate {
                                Text("上次查询：\(fetched.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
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
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    .padding(14)
                }
            }

            // 主面板显示开关:配额进度条 / 本次会话流量条(即时生效并持久化)
            groupedSection(title: "主面板流量条显示") {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: "显示订阅流量配额进度条",
                        subtitle: "在主面板显示已启用流量源的配额进度条",
                        isOn: Binding(
                            get: { appState.showQuotaBars },
                            set: { appState.updateShowQuotaBars($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    rowDivider

                    settingsToggleRow(
                        title: "显示本次会话流量条",
                        subtitle: "在主面板显示本次会话的下载 / 上传流量，缺省回退展示",
                        isOn: Binding(
                            get: { appState.showSessionTraffic },
                            set: { appState.updateShowSessionTraffic($0) }
                        )
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }

            // 预览与主面板对应拆为两张独立卡片:配额预览、本次会话流量预览(不再混在一张卡里)
            groupedSection(title: "订阅流量配额预览") {
                subscriptionQuotaPreviewCard
                    .padding(14)
            }

            groupedSection(title: "本次会话流量预览") {
                sessionTrafficPreviewCard
                    .padding(14)
            }
        }
    }

    private func addDraftSubscriptionSource() {
        let name = draft.draftNewSourceName
        let url = draft.draftNewSourceURL
        appState.addSubscriptionSource(name: name, urlString: url)
        draft.draftNewSourceName = ""
        draft.draftNewSourceURL = ""
        draft.subTokenFeedback = "已添加流量源，正在查询余量…"
        Task { await appState.refreshSubscriptionQuota(force: true) }
    }

    private func subscriptionSourceRow(_ source: SubscriptionSourceConfig) -> some View {
        let snapshot = appState.quotaSnapshot(forSourceID: source.id)
        let sourceIndex = appState.subscriptionSources.firstIndex(where: { $0.id == source.id }) ?? 0
        let isFirstSource = sourceIndex == 0
        let isLastSource = sourceIndex >= appState.subscriptionSources.count - 1

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(source.enabled ? .primary : .secondary)
                        .lineLimit(1)

                    if let snapshot {
                        sourceSnapshotBadge(snapshot)
                    } else if !source.enabled {
                        Text("已停用")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("待查询")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(source.urlString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(source.urlString)
            }

            Spacer(minLength: 8)

            // 上移 / 下移排序(顺序持久化到 subscriptionSourcesJSON)
            HStack(spacing: 2) {
                Button {
                    appState.moveSubscriptionSourceUp(id: source.id)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isFirstSource ? .tertiary : .secondary)
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focusEffectDisabled()
                .disabled(isFirstSource)
                .accessibilityLabel("上移")
                .help("上移")

                Button {
                    appState.moveSubscriptionSourceDown(id: source.id)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isLastSource ? .tertiary : .secondary)
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focusEffectDisabled()
                .disabled(isLastSource)
                .accessibilityLabel("下移")
                .help("下移")
            }

            Toggle(
                "",
                isOn: Binding(
                    get: { source.enabled },
                    set: { enabled in
                        appState.setSubscriptionSourceEnabled(id: source.id, enabled: enabled)
                        if enabled {
                            Task { await appState.refreshSubscriptionQuota(force: true) }
                        }
                    }
                )
            )
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)

            Button(role: .destructive) {
                appState.removeSubscriptionSource(id: source.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .focusEffectDisabled()
            .help("删除此流量源")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func sourceSnapshotBadge(_ snapshot: SubscriptionQuotaSnapshot) -> some View {
        switch snapshot.state {
        case .available(let info):
            let ratio = min(1.0, max(0.0, info.usageRatio))
            let percent = Int(round(ratio * 100.0))
            let tint = previewQuotaBarColor(for: ratio)
            Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(info.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(info.totalBytes)) (\(percent)%)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(tint.opacity(isDark ? 0.18 : 0.13), in: Capsule())
                .foregroundStyle(tint)
        case .loading:
            Text("查询中…")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        case .unavailable:
            Text("无用量头")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.orange)
        case .failed(let msg):
            Text("查询失败")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.red)
                .help(msg)
        case .unconfigured:
            EmptyView()
        }
    }

    private func previewQuotaBarColor(for ratio: Double) -> Color {
        if ratio > 0.90 {
            return isDark
                ? Color(red: 253.0 / 255.0, green: 164.0 / 255.0, blue: 175.0 / 255.0)
                : Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
        }
        if ratio >= 0.70 {
            return isDark
                ? Color(red: 252.0 / 255.0, green: 211.0 / 255.0, blue: 77.0 / 255.0)
                : Color(red: 217.0 / 255.0, green: 119.0 / 255.0, blue: 6.0 / 255.0)
        }
        return downloadAccent
    }

    @ViewBuilder
    private var subscriptionQuotaPreviewCard: some View {
        let validSnapshots = appState.availableQuotaSnapshots

        if !appState.showQuotaBars {
            Text("配额进度条已关闭（可在上方开关开启）。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        } else if !validSnapshots.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(validSnapshots) { snapshot in
                    if let info = snapshot.quota {
                        let ratio = min(1.0, max(0.0, info.usageRatio))
                        let percent = Int(round(ratio * 100.0))
                        let barColor = previewQuotaBarColor(for: ratio)
                        let expirySuffix: String = {
                            guard let days = info.remainingDays() else { return "" }
                            return days > 0 ? " · 剩 \(days) 天" : " · 已到期"
                        }()

                        VStack(spacing: 4) {
                            HStack(spacing: 4) {
                                Text("\(snapshot.sourceName)\(expirySuffix)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(info.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(info.totalBytes)) (\(percent)%)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(isDark ? 0.12 : 0.08))
                                    if ratio > 0 {
                                        Capsule()
                                            .fill(barColor.opacity(0.90))
                                            .frame(width: min(geo.size.width, max(4, geo.size.width * ratio)))
                                    }
                                }
                            }
                            .frame(height: 4.5)
                        }
                    }
                }
            }
        } else if appState.isFetchingSubscriptionQuota {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.8)
                    .frame(width: 14, height: 14)
                Text("正在并发查询已启用流量源…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        } else if !appState.hasEnabledSubscriptionSources {
            Text("当前未启用任何流量源。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        } else {
            let reasonText: String = {
                if case .failed(let msg) = appState.subscriptionQuotaState {
                    return "查询失败：\(msg)"
                }
                if case .unavailable(let reason) = appState.subscriptionQuotaState {
                    return reason
                }
                return "尚未获取有效配额，点击上方「立即全部查询」刷新。"
            }()
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(reasonText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var sessionTrafficPreviewCard: some View {
        if appState.showSessionTraffic {
            sessionTrafficPreviewBlock
        } else {
            Text("本次会话流量条已关闭（可在上方开关开启）。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private var sessionTrafficPreviewBlock: some View {
        let downBytes = max(0, appState.downlinkTotalBytes)
        let upBytes = max(0, appState.uplinkTotalBytes)
        let total = Double(downBytes + upBytes)
        let downRatio = total > 0 ? Double(downBytes) / total : 0.0

        return VStack(spacing: 5) {
            HStack {
                Text("本次会话")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("↓ \(SpeedSmoother.formatByteCount(UInt64(downBytes)))  ·  ↑ \(SpeedSmoother.formatByteCount(UInt64(upBytes)))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    if downBytes > 0 && upBytes > 0 {
                        let available = max(0, geo.size.width - 1)
                        let downWidth = min(max(4, available * downRatio), max(4, available - 4))
                        let upWidth = max(4, available - downWidth)
                        HStack(spacing: 1) {
                            Capsule().fill(downloadAccent.opacity(0.85)).frame(width: downWidth)
                            Capsule().fill(uploadAccent.opacity(0.85)).frame(width: upWidth)
                        }
                    } else if downBytes > 0 {
                        Capsule().fill(downloadAccent.opacity(0.85)).frame(width: geo.size.width)
                    } else if upBytes > 0 {
                        Capsule().fill(uploadAccent.opacity(0.85)).frame(width: geo.size.width)
                    }
                }
            }
            .frame(height: 4.5)
        }
    }

    // MARK: - Shared Native Grouped Components

    private func groupedSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        groupedSection(title: title, headerTrailing: { EmptyView() }, content: content)
    }

    private func groupedSection<HeaderTrailing: View, Content: View>(
        title: String,
        @ViewBuilder headerTrailing: () -> HeaderTrailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                headerTrailing()
            }
            .padding(.horizontal, 4)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardSurfaceColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(cardBorderColor, lineWidth: 0.5)
                )
        }
    }

    private func settingsToggleRow(
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(disabled ? .secondary : .primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(hairlineColor)
            .frame(height: 0.5)
    }

    private func inlineFeedbackRow(success: Bool, text: String) -> some View {
        let tint: Color = success
            ? (isDark ? Color(red: 0.25, green: 0.85, blue: 0.55) : .green)
            : (isDark ? Color(red: 0.98, green: 0.45, blue: 0.45) : .red)
        return HStack(alignment: .top, spacing: 5) {
            Image(systemName: success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .lineLimit(3)
        }
    }

    private func keychainStatusBadge(stored: Bool) -> some View {
        let label = stored ? "已存储" : "未设置"
        let color: Color = stored ? (isDark ? Color(red: 0.25, green: 0.85, blue: 0.55) : .green) : .secondary
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(isDark ? 0.20 : 0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var daemonStatusBadge: some View {
        let label: String
        let color: Color
        if appState.helperInstalled {
            if appState.helperStatus?.running == true {
                label = "已安装 · 运行中"
                color = isDark ? Color(red: 0.25, green: 0.85, blue: 0.55) : .green
            } else {
                label = "已安装 · 已停止"
                color = isDark ? Color(red: 0.98, green: 0.68, blue: 0.25) : .orange
            }
        } else {
            label = "未安装"
            color = .secondary
        }
        return Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(isDark ? 0.20 : 0.16), in: Capsule())
            .foregroundStyle(color)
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
        .background(nestedSurfaceColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    // MARK: - Helpers

    private func isValidSubscriptionURL(_ trimmed: String) -> Bool {
        if trimmed.isEmpty { return true }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    private func commitDraftConfigPath() {
        let trimmed = draft.draftConfigPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft.draftConfigPath = trimmed
        if trimmed != appState.effectiveDisplayConfigPath {
            appState.updateConfigPath(trimmed)
        }
    }

    private func chooseConfigFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择 sing-box config.json 文件或所在目录（仅只读解析）"
        if panel.runModal() == .OK, let url = panel.url {
            draft.draftConfigPath = url.path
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
