import Observation
import SingBoxCore
import SwiftUI

@MainActor
@Observable
final class DashboardPanelUIState {
    var maxPanelHeight: CGFloat = FloatingPanelController.absoluteMaxPanelHeight
    var measuredTopChromeHeight: CGFloat = 304
    var measuredFooterHeight: CGFloat = 41
    var measuredGroupsContentHeight: CGFloat = 0
    var isHoveringUpdateCheck: Bool = false
    var hoveredRoutingMode: String?
    var hoveredTakeoverMode: TakeoverMode?
    var hoveredGroupTag: String?
    var hoveredPingGroupTag: String?
    var hoveredNodeKey: String?
    var hoveredFooterAction: String?
}

/// Reusable compact pill button style with hover/press micro-interactions (zero `@State` for CLT compatibility).
private struct PanelPillButtonStyle: ButtonStyle {
    let isHovered: Bool
    let isDark: Bool
    var cornerRadius: CGFloat = 5
    var horizontalPadding: CGFloat = 7
    var height: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        let fillColor: Color
        let borderColor: Color
        if isDark {
            let fillOpacity = configuration.isPressed ? 0.20 : (isHovered ? 0.15 : 0.09)
            let borderOpacity = isHovered ? 0.24 : 0.14
            fillColor = Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(fillOpacity)
            borderColor = Color(red: 148.0 / 255.0, green: 197.0 / 255.0, blue: 255.0 / 255.0).opacity(borderOpacity)
        } else {
            let fillOpacity = configuration.isPressed ? 0.15 : (isHovered ? 0.105 : 0.055)
            let borderOpacity = isHovered ? 0.14 : 0.08
            fillColor = Color.primary.opacity(fillOpacity)
            borderColor = Color.primary.opacity(borderOpacity)
        }

        return configuration.label
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                fillColor,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: 0.5)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Direction B · 精密仪表盘精修版 (348pt compact floating panel)
struct DashboardPanelView: View {
    @Bindable var appState: AppState
    @Bindable var uiState: DashboardPanelUIState
    let onOpenSettings: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void

    // Midnight Slate Navy Dark Mode + Light Mode instrument tokens
    private var downloadAccent: Color {
        isDark
            ? Color(red: 45.0 / 255.0, green: 212.0 / 255.0, blue: 191.0 / 255.0) // #2DD4BF Teal-Emerald
            : Color(red: 0.06, green: 0.72, blue: 0.51)
    }
    private var uploadAccent: Color {
        isDark
            ? Color(red: 129.0 / 255.0, green: 140.0 / 255.0, blue: 248.0 / 255.0) // #818CF8 Indigo
            : Color(red: 0.39, green: 0.40, blue: 0.95)
    }
    private var memoryAccent: Color {
        isDark
            ? Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0) // #38BDF8 Sky Blue
            : Color(red: 0.05, green: 0.65, blue: 0.91)
    }
    private var primaryTextColor: Color {
        isDark
            ? Color(red: 241.0 / 255.0, green: 245.0 / 255.0, blue: 249.0 / 255.0) // #F1F5F9
            : Color.primary
    }
    private var secondaryTextColor: Color {
        isDark
            ? Color(red: 147.0 / 255.0, green: 168.0 / 255.0, blue: 196.0 / 255.0) // #93A8C4
            : Color.secondary
    }
    private var tertiaryTextColor: Color {
        isDark
            ? Color(red: 147.0 / 255.0, green: 168.0 / 255.0, blue: 196.0 / 255.0).opacity(0.72)
            : Color(nsColor: .tertiaryLabelColor)
    }
    private var hairlineColor: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(0.11)
            : Color.primary.opacity(0.09)
    }

    private var isDark: Bool {
        appState.resolvedColorScheme == .dark
    }

    private var panelBackgroundTint: Color {
        // Midnight Slate Navy (#111928 @ 93%) blocks white-window washout while keeping deep navy elegance.
        isDark
            ? Color(red: 17.0 / 255.0, green: 25.0 / 255.0, blue: 40.0 / 255.0).opacity(0.93)
            : Color.white.opacity(0.36)
    }

    private var footerSurfaceTint: Color {
        isDark
            ? Color(red: 10.0 / 255.0, green: 16.0 / 255.0, blue: 28.0 / 255.0).opacity(0.45)
            : Color.clear
    }

    private var innerSpecularRim: some View {
        let shape = RoundedRectangle(cornerRadius: FloatingPanelController.cornerRadius, style: .continuous)
        return Group {
            if isDark {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 148.0 / 255.0, green: 197.0 / 255.0, blue: 255.0 / 255.0).opacity(0.19),
                            Color(red: 148.0 / 255.0, green: 197.0 / 255.0, blue: 255.0 / 255.0).opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
            } else {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.black.opacity(0.09), .black.opacity(0.13)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
            }
        }
        .allowsHitTesting(false)
    }

    private var currentLayoutHeights: (groupsScrollHeight: CGFloat, panelHeight: CGFloat, isScrollable: Bool) {
        let ordered = appState.orderedGroups
        let fallbackGroups = ordered.isEmpty
            ? 54.0
            : ProxyGroupOrdering.naturalListHeight(groups: ordered, expandedTags: appState.expandedGroupTags)
        let effectiveGroups = uiState.measuredGroupsContentHeight > 1.0
            ? Double(uiState.measuredGroupsContentHeight)
            : fallbackGroups
        let chrome = Double(uiState.measuredTopChromeHeight + uiState.measuredFooterHeight)
        let res = FloatingPanelGeometry.layoutHeights(
            chromeHeight: chrome,
            groupsContentHeight: effectiveGroups,
            maxPanelHeight: Double(uiState.maxPanelHeight),
            minPanelHeight: Double(FloatingPanelController.minPanelHeight)
        )
        return (CGFloat(res.groupsScrollHeight), CGFloat(res.panelHeight), res.isScrollable)
    }

    var body: some View {
        let layout = currentLayoutHeights

        VStack(spacing: 0) {
            // Top chrome (all banners + header + telemetry + groups header) — measured live for exact sizing.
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

                // 3b. App Self-Update Strip
                if appState.hasAppUpdate, let appLatest = appState.latestAppUpdate {
                    appUpdateStrip(latest: appLatest)
                    hairline
                }

                // 4. Header: SING-BOX CORE + Status + Native Power Switch + Routing & Takeover Segmented Bars
                headerSection
                hairline

                // 5. 3-Column Monospaced Telemetry + Smooth Dual-Channel Sparkline + Session / Quota Bar
                telemetrySection
                hairline

                // 6a. Outbound Groups Title Bar
                proxyGroupsHeader
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { updateTopChromeHeight(geo.size.height) }
                        .onChange(of: geo.size.height) { _, newHeight in
                            updateTopChromeHeight(newHeight)
                        }
                }
            )

            // 6b. Collapsible Proxy Groups List (exact measured height, capped to fit panel with zero clipping)
            proxyGroupsList(scrollHeight: layout.groupsScrollHeight, isScrollable: layout.isScrollable)

            // 7. Compact Footer — measured live
            VStack(spacing: 0) {
                hairline
                footerSection
            }
            .background(footerSurfaceTint)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { updateFooterHeight(geo.size.height) }
                        .onChange(of: geo.size.height) { _, newHeight in
                            updateFooterHeight(newHeight)
                        }
                }
            )
        }
        .frame(width: FloatingPanelController.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(primaryTextColor)
        .background(panelBackgroundTint)
        .clipShape(RoundedRectangle(cornerRadius: FloatingPanelController.cornerRadius, style: .continuous))
        .overlay(innerSpecularRim)
        .onAppear {
            onPreferredHeightChange(layout.panelHeight)
        }
        .onChange(of: layout.panelHeight) { _, newHeight in
            onPreferredHeightChange(newHeight)
        }
        .onChange(of: appState.expandedGroupTags) { _, _ in
            onPreferredHeightChange(currentLayoutHeights.panelHeight)
        }
        .onChange(of: appState.orderedGroups.count) { _, _ in
            onPreferredHeightChange(currentLayoutHeights.panelHeight)
        }
        .environment(\.colorScheme, appState.resolvedColorScheme)
    }

    private func updateTopChromeHeight(_ height: CGFloat) {
        guard height > 0, abs(uiState.measuredTopChromeHeight - height) > 0.5 else { return }
        uiState.measuredTopChromeHeight = height
        onPreferredHeightChange(currentLayoutHeights.panelHeight)
    }

    private func updateFooterHeight(_ height: CGFloat) {
        guard height > 0, abs(uiState.measuredFooterHeight - height) > 0.5 else { return }
        uiState.measuredFooterHeight = height
        onPreferredHeightChange(currentLayoutHeights.panelHeight)
    }

    private func updateGroupsContentHeight(_ height: CGFloat) {
        guard height > 0, abs(uiState.measuredGroupsContentHeight - height) > 0.5 else { return }
        uiState.measuredGroupsContentHeight = height
        onPreferredHeightChange(currentLayoutHeights.panelHeight)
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
                                .frame(width: 11, height: 11)
                        }
                        Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .foregroundStyle(.white)
                    .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                Spacer()
            }
        }
        .padding(.horizontal, 14)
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
            .focusEffectDisabled()
        }
        .padding(.horizontal, 14)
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
        .padding(.horizontal, 14)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.13))
    }

    private func daemonProgressBanner(label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
                .frame(width: 12, height: 12)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 14)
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
                        .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .foregroundStyle(Color.accentColor)
                .disabled(appState.isDaemonBusy)
            }
            Button {
                appState.openLatestReleaseNotes()
            } label: {
                Text("说明 ↗")
                    .font(.system(size: 10.5, weight: .medium))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .foregroundStyle(appState.helperInstalled ? Color.secondary : Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6.5)
        .background(Color.accentColor.opacity(0.10))
    }

    private func appUpdateStrip(latest: AppUpdateInfo) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.orange)
                .frame(width: 6, height: 6)
            Text("应用可更新")
                .font(.system(size: 11, weight: .medium))
            Text("v\(appState.currentAppVersion) → \(latest.tagName)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if appState.isAppUpdating {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .frame(width: 12, height: 12)
            } else {
                Button {
                    Task { await appState.performAppUpdate() }
                } label: {
                    Text("更新应用")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .foregroundStyle(.orange)
            }
            Button {
                NSWorkspace.shared.open(latest.htmlURL)
            } label: {
                Text("说明 ↗")
                    .font(.system(size: 10.5, weight: .medium))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6.5)
        .background(Color.orange.opacity(0.10))
    }

    // MARK: - Header, Routing & Takeover

    private var headerSection: some View {
        VStack(spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("SING-BOX CORE")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(secondaryTextColor)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)

                        Text(statusLabel)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(primaryTextColor)

                        Text(headerMetaSuffix)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(secondaryTextColor)
                            .lineLimit(1)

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
                                        .foregroundStyle(uiState.isHoveringUpdateCheck ? .primary : .tertiary)
                                }
                            }
                            .frame(width: 16, height: 16)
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
                }

                Spacer()

                // Compact native macOS pill switch (swaps cleanly to mini ProgressView while busy)
                Group {
                    if appState.isDaemonBusy {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 32, height: 18)
                    } else {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { appState.isCoreEffectivelyRunning },
                                set: { _ in appState.handlePowerToggle() }
                            )
                        )
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(downloadAccent)
                        .focusEffectDisabled()
                        .help(powerButtonHelpText)
                    }
                }
            }

            // ROUTING segmented bar (规则 | 全局 | 直连)
            HStack(spacing: 8) {
                Text("ROUTING")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(secondaryTextColor)
                    .frame(width: 48, alignment: .leading)

                HStack(spacing: 2) {
                    ForEach(appState.clashModes, id: \.self) { mode in
                        let selected = mode.lowercased() == appState.currentClashMode.lowercased()
                        let hovered = uiState.hoveredRoutingMode == mode && !selected
                        Button {
                            appState.setClashMode(mode)
                        } label: {
                            Text(shortModeTitle(mode))
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    segmentFill(selected: selected, hovered: hovered),
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(selected ? activeSegmentBorder : Color.clear, lineWidth: isDark ? 0.75 : 0.5)
                                )
                                .shadow(
                                    color: selected ? Color.black.opacity(isDark ? 0.25 : 0.08) : .clear,
                                    radius: selected ? 1.5 : 0,
                                    y: selected ? 0.5 : 0
                                )
                                .foregroundStyle(selected ? primaryTextColor : secondaryTextColor)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .disabled(!appState.connectionState.isConnected)
                        .onHover { isOver in
                            uiState.hoveredRoutingMode = isOver ? mode : (uiState.hoveredRoutingMode == mode ? nil : uiState.hoveredRoutingMode)
                        }
                    }
                }
                .padding(2)
                .background(segmentTrackBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
            }

            // Mutually exclusive Takeover Mode row: 接管 [TUN | 系统代理]
            HStack(spacing: 8) {
                Text("接管")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(secondaryTextColor)
                    .frame(width: 48, alignment: .leading)

                HStack(spacing: 2) {
                    ForEach(TakeoverMode.allCases) { mode in
                        let selected = appState.takeoverMode == mode
                        let hovered = uiState.hoveredTakeoverMode == mode && !selected
                        Button {
                            Task { await appState.setTakeoverMode(mode) }
                        } label: {
                            HStack(spacing: 4) {
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                if mode == .systemProxy, let port = appState.mixedInboundPort, selected {
                                    Text(":\(port)")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(secondaryTextColor)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                segmentFill(selected: selected, hovered: hovered),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(selected ? activeSegmentBorder : Color.clear, lineWidth: isDark ? 0.75 : 0.5)
                            )
                            .shadow(
                                color: selected ? Color.black.opacity(isDark ? 0.25 : 0.08) : .clear,
                                radius: selected ? 1.5 : 0,
                                y: selected ? 0.5 : 0
                            )
                            .foregroundStyle(selected ? primaryTextColor : secondaryTextColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .disabled(appState.isDaemonBusy || !appState.helperInstalled)
                        .onHover { isOver in
                            uiState.hoveredTakeoverMode = isOver ? mode : (uiState.hoveredTakeoverMode == mode ? nil : uiState.hoveredTakeoverMode)
                        }
                    }
                }
                .padding(2)
                .background(segmentTrackBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
                .opacity((appState.isDaemonBusy || !appState.helperInstalled) ? 0.55 : 1.0)
                .help(appState.helperInstalled
                      ? "在 TUN 虚拟网卡与系统 HTTP/HTTPS/SOCKS 代理之间互斥切换（自动清理防止断网）"
                      : "需先初始化本机守护服务才能切换接管模式")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var segmentTrackBackground: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(0.08)
            : Color.primary.opacity(0.055)
    }

    private var activeSegmentBorder: Color {
        isDark
            ? Color(red: 148.0 / 255.0, green: 197.0 / 255.0, blue: 255.0 / 255.0).opacity(0.20)
            : Color.black.opacity(0.08)
    }

    private func segmentFill(selected: Bool, hovered: Bool) -> Color {
        if selected {
            return isDark
                ? Color(red: 37.0 / 255.0, green: 54.0 / 255.0, blue: 83.0 / 255.0) // #253653
                : Color(nsColor: .controlBackgroundColor)
        }
        if hovered {
            return isDark
                ? Color(red: 148.0 / 255.0, green: 184.0 / 255.0, blue: 232.0 / 255.0).opacity(0.09)
                : Color.primary.opacity(0.045)
        }
        return .clear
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
        case .connected: return "运行中"
        case .connecting: return "连接中"
        case .stopped: return "已停止"
        case .disconnected: return "未连接"
        }
    }

    private var headerMetaSuffix: String {
        let modeText = appState.takeoverMode == .tun ? "TUN" : "PROXY"
        let versionText = appState.coreVersion == "—" ? "" : " · v\(appState.coreVersion)"
        if appState.connectionState.isConnected {
            return "· \(modeText)\(versionText)"
        }
        return versionText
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
        VStack(spacing: 9) {
            // 3-Column Monospaced Readout strictly aligned with the panel's 14pt outer horizontal axis
            HStack(spacing: 0) {
                telemetryColumn(
                    title: "DOWNLOAD",
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.downlinkBytesPerSecond),
                    accent: downloadAccent,
                    leadingInset: 0,
                    trailingInset: 8
                )
                Rectangle().fill(hairlineColor).frame(width: 0.5, height: 28)
                telemetryColumn(
                    title: "UPLOAD",
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.uplinkBytesPerSecond),
                    accent: uploadAccent,
                    leadingInset: 10,
                    trailingInset: 8
                )
                Rectangle().fill(hairlineColor).frame(width: 0.5, height: 28)
                telemetryColumn(
                    title: "MEMORY",
                    formatted: SpeedSmoother.formatByteCount(appState.memoryBytes),
                    accent: memoryAccent,
                    leadingInset: 10,
                    trailingInset: 0
                )
            }

            // Frameless smooth Bezier dual-channel sparkline (right-aligned 42 slots)
            DualChannelSparkline(
                samples: appState.speedHistory,
                maxSlots: 42,
                downloadColor: downloadAccent,
                uploadColor: uploadAccent,
                isDark: isDark
            )
            .frame(height: 42)

            // Session Traffic / Multi-Source VPS Subscription Quota Stack
            // 两条均受设置开关控制，可独立开关；两者都保留时会话流量在上、配额在下（间距 7pt）
            let quotas = appState.availableQuotaSnapshots
            let showQuotas = appState.showQuotaBars && !quotas.isEmpty
            let showSession = appState.showSessionTraffic
            if showQuotas || showSession {
                VStack(spacing: 7) {
                    if showSession {
                        sessionTrafficBar
                    }
                    if showQuotas {
                        multiSubscriptionQuotaStack(snapshots: quotas)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func quotaBarColor(for ratio: Double) -> Color {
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

    private func multiSubscriptionQuotaStack(snapshots: [SubscriptionQuotaSnapshot]) -> some View {
        VStack(spacing: 6) {
            ForEach(snapshots) { snapshot in
                if let quota = snapshot.quota {
                    singleCompactQuotaRow(name: snapshot.sourceName, quota: quota)
                }
            }
        }
    }

    private func singleCompactQuotaRow(name: String, quota: SubscriptionQuotaInfo) -> some View {
        let ratio = min(1.0, max(0.0, quota.usageRatio))
        let percent = Int(round(ratio * 100.0))
        let barColor = quotaBarColor(for: ratio)
        let expirySuffix: String
        if let days = quota.remainingDays() {
            expirySuffix = days > 0 ? " · 剩 \(days) 天" : " · 已到期"
        } else {
            expirySuffix = ""
        }

        return VStack(spacing: 3.5) {
            HStack(spacing: 4) {
                Text("\(name)\(expirySuffix)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(quota.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(quota.totalBytes)) (\(percent)%)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(isDark ? 0.11 : 0.07))
                    if ratio > 0 {
                        Capsule()
                            .fill(barColor.opacity(0.90))
                            .frame(width: min(geo.size.width, max(4, geo.size.width * ratio)))
                    }
                }
            }
            .frame(height: 3.5)
        }
    }

    private var sessionTrafficBar: some View {
        let downBytes = max(0, appState.downlinkTotalBytes)
        let upBytes = max(0, appState.uplinkTotalBytes)
        let total = Double(downBytes + upBytes)
        let downRatio = total > 0 ? Double(downBytes) / total : 0.0

        return VStack(spacing: 4) {
            HStack {
                Text("本次会话")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("↓ \(SpeedSmoother.formatByteCount(UInt64(downBytes)))  ·  ↑ \(SpeedSmoother.formatByteCount(UInt64(upBytes)))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    if downBytes > 0 && upBytes > 0 {
                        let available = max(0, geo.size.width - 1)
                        let downWidth = min(max(4, available * downRatio), max(4, available - 4))
                        let upWidth = max(4, available - downWidth)
                        HStack(spacing: 1) {
                            Capsule()
                                .fill(downloadAccent.opacity(0.85))
                                .frame(width: downWidth)
                            Capsule()
                                .fill(uploadAccent.opacity(0.85))
                                .frame(width: upWidth)
                        }
                    } else if downBytes > 0 {
                        Capsule()
                            .fill(downloadAccent.opacity(0.85))
                            .frame(width: geo.size.width)
                    } else if upBytes > 0 {
                        Capsule()
                            .fill(uploadAccent.opacity(0.85))
                            .frame(width: geo.size.width)
                    }
                }
            }
            .frame(height: 3.5)
        }
    }

    private func telemetryColumn(
        title: String,
        formatted: String,
        accent: Color,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) -> some View {
        let parts = splitMetricValueAndUnit(formatted)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(secondaryTextColor)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.number)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(primaryTextColor)
                if !parts.unit.isEmpty {
                    Text(parts.unit)
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(secondaryTextColor)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
    }

    private func splitMetricValueAndUnit(_ text: String) -> (number: String, unit: String) {
        if let spaceIdx = text.firstIndex(of: " ") {
            let num = String(text[..<spaceIdx])
            let unit = String(text[text.index(after: spaceIdx)...])
            return (num, unit)
        }
        return (text, "")
    }

    // MARK: - Proxy Groups

    private var proxyGroupsHeader: some View {
        let ordered = appState.orderedGroups
        return HStack {
            Text("OUTBOUND GROUPS")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(secondaryTextColor)
            Spacer()
            Text("\(ordered.count) 组 · \(appState.connectionsOut) 连接")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(tertiaryTextColor)
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 6)
    }

    private func proxyGroupsList(scrollHeight: CGFloat, isScrollable: Bool) -> some View {
        let ordered = appState.orderedGroups
        return Group {
            if ordered.isEmpty {
                HStack {
                    Spacer()
                    Text(emptyGroupsPlaceholderText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 20)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { updateGroupsContentHeight(geo.size.height) }
                            .onChange(of: geo.size.height) { _, newHeight in
                                updateGroupsContentHeight(newHeight)
                            }
                    }
                )
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, group in
                            proxyGroupBlock(group)
                            if index < ordered.count - 1 {
                                hairline
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { updateGroupsContentHeight(geo.size.height) }
                                .onChange(of: geo.size.height) { _, newHeight in
                                    updateGroupsContentHeight(newHeight)
                                }
                        }
                    )
                }
                .frame(height: max(0, scrollHeight))
                .mask {
                    if isScrollable {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(
                                colors: [.black, .black.opacity(0.18)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 12)
                        }
                    } else {
                        Color.black
                    }
                }
            }
        }
    }

    private var emptyGroupsPlaceholderText: String {
        if !appState.connectionState.isConnected {
            return "连接 sing-box API 后展示节点组"
        }
        if !appState.groups.isEmpty && appState.orderedGroups.isEmpty {
            return "所有节点组已在设置中隐藏"
        }
        return "暂无可展示节点组"
    }

    private func proxyGroupBlock(_ group: ProxyGroup) -> some View {
        let isExpanded = appState.expandedGroupTags.contains(group.tag)
        let isTesting = appState.testingGroupTags.contains(group.tag)
        let isHovered = uiState.hoveredGroupTag == group.tag

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    appState.toggleGroupExpanded(group.tag)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)

                        Text(group.tag)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryTextColor)
                            .lineLimit(1)

                        if group.isSelectedNestedGroup {
                            Text("→ \(group.selected)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tertiaryTextColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else {
                            Text(group.selected)
                                .font(.system(size: 11))
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        if let delay = group.selectedDelay {
                            Text("\(delay) ms")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(latencyColor(delay))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()

                // Fixed trailing PING column (36pt) so all rows align vertically even when PING is hidden.
                if group.canURLTest {
                    Button {
                        appState.urlTest(groupTag: group.tag)
                    } label: {
                        if isTesting {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.62)
                                .frame(width: 24, height: 14)
                        } else {
                            Text("PING")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(isDark ? primaryTextColor : secondaryTextColor)
                        }
                    }
                    .buttonStyle(
                        PanelPillButtonStyle(
                            isHovered: uiState.hoveredPingGroupTag == group.tag,
                            isDark: isDark,
                            cornerRadius: 4,
                            horizontalPadding: 5,
                            height: 18
                        )
                    )
                    .frame(width: 36, alignment: .trailing)
                    .focusEffectDisabled()
                    .disabled(isTesting || !appState.connectionState.isConnected)
                    .onHover { over in
                        uiState.hoveredPingGroupTag = over ? group.tag : (uiState.hoveredPingGroupTag == group.tag ? nil : uiState.hoveredPingGroupTag)
                    }
                    .help("对该节点组执行 URLTest 延迟测速")
                } else {
                    Color.clear
                        .frame(width: 36, height: 18)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .background(isHovered ? Color.primary.opacity(isDark ? 0.05 : 0.035) : Color.clear)
            .onHover { over in
                uiState.hoveredGroupTag = over ? group.tag : (uiState.hoveredGroupTag == group.tag ? nil : uiState.hoveredGroupTag)
            }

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
        let nodeKey = "\(group.tag)::\(item.tag)"
        let isHovered = group.selectable && uiState.hoveredNodeKey == nodeKey

        return Button {
            guard group.selectable else { return }
            appState.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isSelected ? downloadAccent : Color.clear)
                    .overlay(Circle().stroke(isSelected ? downloadAccent : Color.primary.opacity(0.22), lineWidth: 1))
                    .frame(width: 6.5, height: 6.5)

                Text(item.isNestedGroup ? "→ \(item.tag)" : item.tag)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? primaryTextColor : secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if item.isBuiltinNonProxy {
                    Text(builtinOutboundLabel(item.type))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                } else if item.urlTestDelay > 0 {
                    // Calibrated inline latency bar (faster = longer bar) + full-opacity latency readout
                    let ratio = LatencyRating.barFraction(for: item.urlTestDelay)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(isDark ? 0.12 : 0.08))
                        Capsule()
                            .fill(latencyColor(item.urlTestDelay))
                            .frame(width: 28 * ratio)
                    }
                    .frame(width: 28, height: 3)

                    Text("\(item.urlTestDelay) ms")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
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
                isSelected
                    ? downloadAccent.opacity(isDark ? 0.15 : 0.10)
                    : (isHovered ? Color.primary.opacity(isDark ? 0.06 : 0.045) : Color.clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(!group.selectable)
        .onHover { over in
            if group.selectable {
                uiState.hoveredNodeKey = over ? nodeKey : (uiState.hoveredNodeKey == nodeKey ? nil : uiState.hoveredNodeKey)
            }
        }
    }

    private func builtinOutboundLabel(_ type: String) -> String {
        switch type.lowercased() {
        case "direct": return "直连"
        case "block", "reject": return "拦截"
        case "dns": return "DNS"
        default: return type
        }
    }

    private func latencyColor(_ ms: Int32) -> Color {
        switch LatencyRating.tier(for: ms) {
        case .good:
            // < 250 ms: Teal-Emerald (#2DD4BF Dark / Emerald Light)
            return downloadAccent
        case .normal:
            // 250 ... 500 ms: Warm Amber (#FCD34D Dark / #D97706 Light)
            return isDark
                ? Color(red: 252.0 / 255.0, green: 211.0 / 255.0, blue: 77.0 / 255.0)
                : Color(red: 217.0 / 255.0, green: 119.0 / 255.0, blue: 6.0 / 255.0)
        case .slow:
            // > 500 ms or timeout: High-Contrast Coral-Red (#FDA4AF Dark / #DC2626 Light)
            return isDark
                ? Color(red: 253.0 / 255.0, green: 164.0 / 255.0, blue: 175.0 / 255.0)
                : Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
        }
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
                    .foregroundStyle(secondaryTextColor)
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
                    .foregroundStyle(primaryTextColor)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(
                PanelPillButtonStyle(
                    isHovered: uiState.hoveredFooterAction == "dashboard",
                    isDark: isDark,
                    cornerRadius: 5,
                    horizontalPadding: 7,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "dashboard" : (uiState.hoveredFooterAction == "dashboard" ? nil : uiState.hoveredFooterAction)
            }
            .help("打开 sing-box 官方 Web Dashboard")

            Button {
                appState.copyProxyEnvToPasteboard()
            } label: {
                Text("Proxy Env")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(primaryTextColor)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(
                PanelPillButtonStyle(
                    isHovered: uiState.hoveredFooterAction == "proxyenv",
                    isDark: isDark,
                    cornerRadius: 5,
                    horizontalPadding: 7,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "proxyenv" : (uiState.hoveredFooterAction == "proxyenv" ? nil : uiState.hoveredFooterAction)
            }
            .help("复制终端代理环境变量")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(primaryTextColor)
                    .frame(width: 14)
            }
            .buttonStyle(
                PanelPillButtonStyle(
                    isHovered: uiState.hoveredFooterAction == "settings",
                    isDark: isDark,
                    cornerRadius: 5,
                    horizontalPadding: 5,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "settings" : (uiState.hoveredFooterAction == "settings" ? nil : uiState.hoveredFooterAction)
            }
            .help("打开设置（⌘,）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

// MARK: - Smooth Frameless Dual-Channel Sparkline Canvas

struct DualChannelSparkline: View {
    let samples: [SpeedSample]
    let maxSlots: Int
    let downloadColor: Color
    let uploadColor: Color
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let insetY: CGFloat = 4
            let plotW = max(1, size.width)
            let plotH = max(1, size.height - insetY * 2)
            let bottomY = insetY + plotH

            // Delicate 50% dashed midline
            var midLine = Path()
            midLine.move(to: CGPoint(x: 0, y: insetY + plotH * 0.5))
            midLine.addLine(to: CGPoint(x: plotW, y: insetY + plotH * 0.5))
            context.stroke(
                midLine,
                with: .color(.primary.opacity(isDark ? 0.10 : 0.075)),
                style: StrokeStyle(lineWidth: 0.5, dash: [2.5, 3])
            )

            // Crisp bottom baseline hairline
            var baseLine = Path()
            baseLine.move(to: CGPoint(x: 0, y: bottomY))
            baseLine.addLine(to: CGPoint(x: plotW, y: bottomY))
            context.stroke(
                baseLine,
                with: .color(.primary.opacity(isDark ? 0.14 : 0.10)),
                style: StrokeStyle(lineWidth: 0.5)
            )

            guard samples.count >= 2 else { return }

            let rawMax = samples.reduce(0.0) { acc, item in
                max(acc, max(item.downlinkBytesPerSecond, item.uplinkBytesPerSecond))
            }
            // 12% top headroom so peaks never kiss the top edge
            let maxRate = max(1024.0, rawMax * 1.12)

            // Right-aligned fixed-slot X layout so cold-start 2–5 points never stretch across full width
            let slotCount = max(2, maxSlots)
            let visibleSamples = samples.count > slotCount ? Array(samples.suffix(slotCount)) : samples
            let stepX = plotW / CGFloat(slotCount - 1)
            let startSlot = slotCount - visibleSamples.count

            func points(for value: (SpeedSample) -> Double) -> [CGPoint] {
                visibleSamples.enumerated().map { index, sample in
                    let x = CGFloat(startSlot + index) * stepX
                    let norm = min(1.0, max(0.0, value(sample) / maxRate))
                    let y = bottomY - CGFloat(norm) * plotH
                    return CGPoint(x: x, y: y)
                }
            }

            func smoothPath(from pts: [CGPoint]) -> Path {
                var path = Path()
                guard let first = pts.first else { return path }
                path.move(to: first)
                guard pts.count >= 2 else { return path }
                if pts.count == 2 {
                    path.addLine(to: pts[1])
                    return path
                }

                // Monotone cubic Hermite interpolation (Fritsch-Carlson) for smooth, zero-overshoot instrument curves.
                let n = pts.count
                var dx = [CGFloat](repeating: 0, count: n - 1)
                var dy = [CGFloat](repeating: 0, count: n - 1)
                var slopes = [CGFloat](repeating: 0, count: n - 1)
                for i in 0..<(n - 1) {
                    dx[i] = max(0.001, pts[i + 1].x - pts[i].x)
                    dy[i] = pts[i + 1].y - pts[i].y
                    slopes[i] = dy[i] / dx[i]
                }

                var tangents = [CGFloat](repeating: 0, count: n)
                tangents[0] = slopes[0]
                tangents[n - 1] = slopes[n - 2]
                for i in 1..<(n - 1) {
                    if slopes[i - 1] * slopes[i] <= 0 {
                        tangents[i] = 0
                    } else {
                        tangents[i] = (slopes[i - 1] + slopes[i]) * 0.5
                    }
                }

                // Limit tangents to preserve monotonicity & prevent vertical overshoot
                for i in 0..<(n - 1) {
                    if abs(slopes[i]) < 0.0001 {
                        tangents[i] = 0
                        tangents[i + 1] = 0
                    } else {
                        let a = tangents[i] / slopes[i]
                        let b = tangents[i + 1] / slopes[i]
                        let mag = hypot(a, b)
                        if mag > 3.0 {
                            let scale = 3.0 / mag
                            tangents[i] = scale * a * slopes[i]
                            tangents[i + 1] = scale * b * slopes[i]
                        }
                    }
                }

                for i in 0..<(n - 1) {
                    let p0 = pts[i]
                    let p1 = pts[i + 1]
                    let h = dx[i]
                    let c1y = min(bottomY, max(insetY, p0.y + tangents[i] * h / 3.0))
                    let c2y = min(bottomY, max(insetY, p1.y - tangents[i + 1] * h / 3.0))
                    let c1 = CGPoint(x: p0.x + h / 3.0, y: c1y)
                    let c2 = CGPoint(x: p1.x - h / 3.0, y: c2y)
                    path.addCurve(to: p1, control1: c1, control2: c2)
                }
                return path
            }

            let downPts = points { $0.downlinkBytesPerSecond }
            let downLine = smoothPath(from: downPts)
            if let firstX = downPts.first?.x, let lastX = downPts.last?.x {
                var downFill = downLine
                downFill.addLine(to: CGPoint(x: lastX, y: bottomY))
                downFill.addLine(to: CGPoint(x: firstX, y: bottomY))
                downFill.closeSubpath()

                context.fill(
                    downFill,
                    with: .linearGradient(
                        Gradient(colors: [downloadColor.opacity(0.24), downloadColor.opacity(0.01)]),
                        startPoint: CGPoint(x: 0, y: insetY),
                        endPoint: CGPoint(x: 0, y: bottomY)
                    )
                )
            }
            context.stroke(
                downLine,
                with: .color(downloadColor),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )

            let upPts = points { $0.uplinkBytesPerSecond }
            let upLine = smoothPath(from: upPts)
            context.stroke(
                upLine,
                with: .color(uploadColor.opacity(0.88)),
                style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
            )
        }
    }
}
