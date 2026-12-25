import Observation
import SingBoxCore
import SwiftUI

@MainActor
@Observable
final class DashboardPanelUIState {
    var isHoveringUpdateCheck: Bool = false
}

/// Direction B · 精密仪表盘精修版 (348pt compact floating panel)
struct DashboardPanelView: View {
    @Bindable var appState: AppState
    @Bindable var uiState: DashboardPanelUIState
    let onOpenSettings: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void

    // Precision instrument accent palette
    private let downloadAccent = Color(red: 0.06, green: 0.72, blue: 0.51) // Emerald
    private let uploadAccent = Color(red: 0.39, green: 0.40, blue: 0.95)   // Indigo
    private let memoryAccent = Color(red: 0.05, green: 0.65, blue: 0.91)   // Sky Blue
    private let hairlineColor = Color.primary.opacity(0.09)

    var body: some View {
        VStack(spacing: 0) {
            // 0. Missing Environment One-Click Setup Card
            if appState.needsEnvironmentSetup {
                setupWizardBanner
                hairline
            }

            // 1. Disconnected Error Banner
            if let errorMessage = appState.connectionState.errorMessage {
                errorBanner(message: errorMessage)
                hairline
            }

            // 1b. External sing-box TUN Conflict Warning Banner
            if !appState.externalConflictPIDs.isEmpty {
                conflictBanner(pids: appState.externalConflictPIDs)
                hairline
            }

            // 1c. Daemon Busy Progress Strip
            if appState.isDaemonBusy, let opLabel = appState.daemonOperationLabel {
                daemonProgressBanner(label: opLabel)
                hairline
            }

            // 2. Transient Toast
            if let toast = appState.toastMessage {
                toastBanner(message: toast)
                hairline
            }

            // 3. Core Update Strip
            if appState.hasCoreUpdate, let latest = appState.latestRelease {
                coreUpdateStrip(latest: latest)
                hairline
            }

            // 4. Header: SING-BOX CORE + Version/Status + Power + Routing Segmented Control
            headerSection
            hairline

            // 5. 3-Column Monospaced Telemetry + Dual-Channel Sparkline + Session Bar
            telemetrySection
            hairline

            // 6. Collapsible Proxy Groups
            proxyGroupsSection
            hairline

            // 7. Compact Footer
            footerSection
        }
        .frame(width: FloatingPanelController.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { onPreferredHeightChange(geo.size.height) }
                    .onChange(of: geo.size.height) { _, newHeight in
                        onPreferredHeightChange(newHeight)
                    }
            }
        )
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var hairline: some View {
        Rectangle()
            .fill(hairlineColor)
            .frame(height: 0.5)
    }

    // MARK: - Banners

    private var setupWizardBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("检测到本机尚未初始化 sing-box 托管环境")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Button {
                    Task { await appState.runOneClickSetupWizard() }
                } label: {
                    HStack(spacing: 5) {
                        if appState.isRunningSetupWizard {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.7)
                        }
                        Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.09))
    }

    private func errorBanner(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("重连") {
                appState.reconnect()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.11))
    }

    private func toastBanner(message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05))
    }

    private func conflictBanner(pids: [Int32]) -> some View {
        let pidText = pids.map(String.init).joined(separator: ", ")
        return HStack(spacing: 8) {
            Image(systemName: "shield.lefthalf.filled.trianglebadge.exclamationmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            Text("检测到外部 sing-box 进程（PID \(pidText)），请先退出 GUI.for.SingBox 再由本机守护启动")
                .font(.system(size: 10.5))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.13))
    }

    private func daemonProgressBanner(label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.10))
    }

    private func coreUpdateStrip(latest: CoreReleaseInfo) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
            Text("核心可更新")
                .font(.system(size: 11, weight: .medium))
            Text("v\(appState.coreVersion) → \(latest.tagName)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if appState.helperInstalled {
                Button {
                    Task { await appState.performCoreUpdate(targetVersion: latest.tagName) }
                } label: {
                    Text(appState.isDaemonBusy ? "更新中…" : "一键更新")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(appState.isDaemonBusy)
            }
            Button {
                appState.openLatestReleaseNotes()
            } label: {
                Text("说明 ↗")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(appState.helperInstalled ? Color.secondary : Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
        .background(Color.accentColor.opacity(0.10))
    }

    // MARK: - Header & Routing

    private var headerSection: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("SING-BOX CORE")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)

                        Button {
                            Task { await appState.checkCoreUpdate(force: true) }
                        } label: {
                            Group {
                                if appState.isCheckingUpdates {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.6)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(uiState.isHoveringUpdateCheck ? .primary : .secondary)
                                }
                            }
                            .frame(width: 18, height: 18)
                            .background(
                                Circle().fill(uiState.isHoveringUpdateCheck ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .onHover { hovering in
                            uiState.isHoveringUpdateCheck = hovering
                        }
                        .help("检查 sing-box 核心版本更新")
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                        Text(statusLabel)
                            .font(.system(size: 12.5, weight: .semibold, design: appState.connectionState.isConnected ? .monospaced : .default))
                        Text("v\(appState.coreVersion)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                    }
                }

                Spacer()

                Button {
                    appState.handlePowerToggle()
                } label: {
                    Group {
                        if appState.isDaemonBusy {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "power")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(appState.isCoreEffectivelyRunning ? downloadAccent : .secondary)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(
                        (appState.isCoreEffectivelyRunning ? downloadAccent.opacity(0.14) : Color.primary.opacity(0.06)),
                        in: Circle()
                    )
                    .overlay(
                        Circle().stroke(
                            appState.isCoreEffectivelyRunning ? downloadAccent.opacity(0.35) : hairlineColor,
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(.plain)
                .disabled(appState.isDaemonBusy)
                .help(powerButtonHelpText)
            }

            // ROUTING segmented bar
            HStack(spacing: 8) {
                Text("ROUTING")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)

                HStack(spacing: 2) {
                    ForEach(appState.clashModes, id: \.self) { mode in
                        let selected = mode.lowercased() == appState.currentClashMode.lowercased()
                        Button {
                            appState.setClashMode(mode)
                        } label: {
                            Text(shortModeTitle(mode))
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!appState.connectionState.isConnected)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(hairlineColor, lineWidth: 0.5))
            }

            // Mutually exclusive Takeover Mode row: 接管 [TUN | 系统代理]
            HStack(spacing: 8) {
                Text("接管")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)

                HStack(spacing: 2) {
                    ForEach(TakeoverMode.allCases) { mode in
                        let selected = appState.takeoverMode == mode
                        Button {
                            Task { await appState.setTakeoverMode(mode) }
                        } label: {
                            HStack(spacing: 4) {
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                if mode == .systemProxy, let port = appState.mixedInboundPort, selected {
                                    Text(":\(port)")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                selected ? Color.primary.opacity(0.11) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isDaemonBusy || !appState.helperInstalled)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(hairlineColor, lineWidth: 0.5))
                .opacity((appState.isDaemonBusy || !appState.helperInstalled) ? 0.55 : 1.0)
                .help(appState.helperInstalled
                      ? "在 TUN 虚拟网卡与系统 HTTP/HTTPS/SOCKS 代理之间互斥切换（自动清理防止断网）"
                      : "需先初始化本机守护服务才能切换接管模式")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var powerButtonHelpText: String {
        if appState.isDaemonBusy {
            return appState.daemonOperationLabel ?? "守护操作执行中…"
        }
        if appState.hasUnmanagedExternalConflict {
            return "外部 sing-box 正在运行（需先退出 GUI.for.SingBox 才能由本机守护启动）"
        }
        if appState.helperInstalled {
            return appState.isCoreEffectivelyRunning ? "停止 sing-box 核心服务" : "启动 sing-box 核心服务"
        }
        return appState.connectionState.isConnected
            ? "运行 sudo ./scripts/install-daemon.sh 启用核心启停"
            : "重新连接本机 API"
    }

    private var statusDotColor: Color {
        switch appState.connectionState {
        case .connected: return downloadAccent
        case .connecting: return .orange
        case .stopped: return .secondary
        case .disconnected: return .red
        }
    }

    private var statusLabel: String {
        switch appState.connectionState {
        case .connected:
            return appState.takeoverMode.runningBadgeTitle
        case .connecting:
            return "连接中"
        case .stopped:
            return "已停止"
        case .disconnected:
            return "未连接"
        }
    }

    private func shortModeTitle(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return "规则"
        case "global": return "全局"
        case "direct": return "直连"
        default: return mode
        }
    }

    // MARK: - Telemetry & Sparkline

    private var telemetrySection: some View {
        VStack(spacing: 10) {
            // 3-Column Monospaced Readout
            HStack(spacing: 0) {
                telemetryColumn(
                    title: "DOWNLOAD",
                    value: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.downlinkBytesPerSecond),
                    accent: downloadAccent
                )
                Rectangle().fill(hairlineColor).frame(width: 0.5, height: 28)
                telemetryColumn(
                    title: "UPLOAD",
                    value: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.uplinkBytesPerSecond),
                    accent: uploadAccent
                )
                Rectangle().fill(hairlineColor).frame(width: 0.5, height: 28)
                telemetryColumn(
                    title: "MEMORY",
                    value: SpeedSmoother.formatByteCount(appState.memoryBytes),
                    accent: memoryAccent
                )
            }

            // Dual-channel Sparkline
            DualChannelSparkline(
                samples: appState.speedHistory,
                downloadColor: downloadAccent,
                uploadColor: uploadAccent
            )
            .frame(height: 44)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairlineColor, lineWidth: 0.5))

            // Session Traffic / Subscription Quota Bar
            if case .available(let quota) = appState.subscriptionQuotaState {
                subscriptionQuotaBar(quota: quota)
            } else {
                sessionTrafficBar
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func subscriptionQuotaBar(quota: SubscriptionQuotaInfo) -> some View {
        let ratio = quota.usageRatio
        let percent = Int(round(ratio * 100.0))
        let barColor: Color = ratio >= 0.90 ? .red : (ratio >= 0.75 ? .orange : downloadAccent)
        let expirySuffix: String
        if let days = quota.remainingDays() {
            expirySuffix = days > 0 ? " · 剩余 \(days) 天" : " · 已到期"
        } else {
            expirySuffix = ""
        }

        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("订阅流量\(expirySuffix)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(SubscriptionQuotaInfo.formatGigabytes(quota.usedBytes)) / \(SubscriptionQuotaInfo.formatGigabytes(quota.totalBytes)) · \(percent)%")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    if ratio > 0 {
                        Capsule()
                            .fill(barColor.opacity(0.88))
                            .frame(width: max(4, geo.size.width * ratio))
                    }
                }
            }
            .frame(height: 3.5)
        }
    }

    private var sessionTrafficBar: some View {
        VStack(spacing: 4) {
            HStack {
                Text("本次会话")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("↓ \(SpeedSmoother.formatByteCount(UInt64(max(0, appState.downlinkTotalBytes))))  ·  ↑ \(SpeedSmoother.formatByteCount(UInt64(max(0, appState.uplinkTotalBytes))))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let total = Double(max(0, appState.downlinkTotalBytes + appState.uplinkTotalBytes))
                let downRatio = total > 0 ? Double(max(0, appState.downlinkTotalBytes)) / total : 0.0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    if total > 0 {
                        HStack(spacing: 1) {
                            Capsule()
                                .fill(downloadAccent.opacity(0.85))
                                .frame(width: max(4, geo.size.width * downRatio))
                            Capsule()
                                .fill(uploadAccent.opacity(0.85))
                        }
                    }
                }
            }
            .frame(height: 3.5)
        }
    }

    private func telemetryColumn(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    // MARK: - Proxy Groups

    private var hasActiveTopBanners: Bool {
        appState.needsEnvironmentSetup
            || appState.connectionState.errorMessage != nil
            || !appState.externalConflictPIDs.isEmpty
            || appState.isDaemonBusy
            || appState.toastMessage != nil
            || (appState.hasCoreUpdate && appState.latestRelease != nil)
    }

    private var proxyGroupsSection: some View {
        let ordered = appState.orderedGroups
        let maxGroupsHeight: Double = hasActiveTopBanners ? 190.0 : 240.0
        let scrollHeight = CGFloat(
            ProxyGroupOrdering.estimatedListHeight(
                groups: ordered,
                expandedTags: appState.expandedGroupTags,
                maxHeight: maxGroupsHeight
            )
        )

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("OUTBOUND GROUPS")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(ordered.count) 组 · \(appState.connectionsOut) 连接")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 9)
            .padding(.bottom, 6)

            if ordered.isEmpty {
                HStack {
                    Spacer()
                    Text(appState.connectionState.isConnected ? "暂无可展示节点组" : "连接 sing-box API 后展示节点组")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 20)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(ordered) { group in
                            proxyGroupBlock(group)
                            hairline
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: scrollHeight)
            }
        }
    }

    private func proxyGroupBlock(_ group: ProxyGroup) -> some View {
        let isExpanded = appState.expandedGroupTags.contains(group.tag)
        let isPinned = appState.pinnedGroupTags.contains(group.tag)
        let isTesting = appState.testingGroupTags.contains(group.tag)

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    appState.toggleGroupExpanded(group.tag)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)

                        if isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Color.accentColor)
                        }

                        Text(group.tag)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)

                        Text(group.selected)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 4)

                        if let delay = group.selectedDelay {
                            Text("\(delay) ms")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(latencyColor(delay))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    appState.urlTest(groupTag: group.tag)
                } label: {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 34, height: 18)
                    } else {
                        Text("PING")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isTesting || !appState.connectionState.isConnected)
                .help("对该节点组执行 URLTest 延迟测速")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(group.items) { item in
                        nodeRow(group: group, item: item)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private func nodeRow(group: ProxyGroup, item: ProxyGroupItem) -> some View {
        let isSelected = item.tag == group.selected

        return Button {
            guard group.selectable else { return }
            appState.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isSelected ? downloadAccent : Color.clear)
                    .overlay(Circle().stroke(isSelected ? downloadAccent : Color.primary.opacity(0.22), lineWidth: 1))
                    .frame(width: 6.5, height: 6.5)

                Text(item.tag)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if item.urlTestDelay > 0 {
                    // Inline proportional latency bar
                    let ratio = min(1.0, max(0.12, Double(item.urlTestDelay) / 450.0))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(latencyColor(item.urlTestDelay))
                            .frame(width: 28 * ratio)
                    }
                    .frame(width: 28, height: 3)

                    Text("\(item.urlTestDelay) ms")
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(latencyColor(item.urlTestDelay))
                        .frame(width: 44, alignment: .trailing)
                } else {
                    Text("—")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                isSelected ? downloadAccent.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!group.selectable)
    }

    private func latencyColor(_ ms: Int32) -> Color {
        if ms <= 120 { return downloadAccent }
        if ms <= 280 { return .orange }
        return .red
    }

    // MARK: - Compact Footer

    private var footerSection: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(appState.endpointHostPortDisplay)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            Button {
                appState.openOfficialDashboard()
            } label: {
                Text("Dashboard ↗")
                    .font(.system(size: 10.5, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("打开 sing-box 官方 Web Dashboard")

            Button {
                appState.copyProxyEnvToPasteboard()
            } label: {
                Text("Proxy Env")
                    .font(.system(size: 10.5, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("复制终端代理环境变量")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("打开设置（⌘,）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

// MARK: - Dual-Channel Sparkline Canvas

struct DualChannelSparkline: View {
    let samples: [SpeedSample]
    let downloadColor: Color
    let uploadColor: Color

    var body: some View {
        Canvas { context, size in
            let insetX: CGFloat = 4
            let insetY: CGFloat = 5
            let plotW = max(1, size.width - insetX * 2)
            let plotH = max(1, size.height - insetY * 2)

            // Subtle mid baseline
            var midLine = Path()
            midLine.move(to: CGPoint(x: insetX, y: insetY + plotH * 0.5))
            midLine.addLine(to: CGPoint(x: insetX + plotW, y: insetY + plotH * 0.5))
            context.stroke(
                midLine,
                with: .color(.primary.opacity(0.06)),
                style: StrokeStyle(lineWidth: 0.5, dash: [3, 3])
            )

            guard samples.count >= 2 else { return }

            let maxRate = max(
                1024.0,
                samples.reduce(0.0) { acc, item in
                    max(acc, max(item.downlinkBytesPerSecond, item.uplinkBytesPerSecond))
                }
            )

            let stepX = plotW / CGFloat(samples.count - 1)

            func makePath(value: (SpeedSample) -> Double) -> Path {
                var path = Path()
                for (index, sample) in samples.enumerated() {
                    let x = insetX + CGFloat(index) * stepX
                    let norm = min(1.0, max(0.0, value(sample) / maxRate))
                    let y = insetY + plotH - CGFloat(norm) * plotH
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                return path
            }

            let downLine = makePath { $0.downlinkBytesPerSecond }
            var downFill = downLine
            downFill.addLine(to: CGPoint(x: insetX + plotW, y: insetY + plotH))
            downFill.addLine(to: CGPoint(x: insetX, y: insetY + plotH))
            downFill.closeSubpath()

            context.fill(
                downFill,
                with: .linearGradient(
                    Gradient(colors: [downloadColor.opacity(0.26), downloadColor.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: insetY),
                    endPoint: CGPoint(x: 0, y: insetY + plotH)
                )
            )
            context.stroke(downLine, with: .color(downloadColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

            let upLine = makePath { $0.uplinkBytesPerSecond }
            context.stroke(upLine, with: .color(uploadColor.opacity(0.9)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
    }
}
