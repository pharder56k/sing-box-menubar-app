import AppKit
import Observation
import SingBoxCore
import SwiftUI

@MainActor
@Observable
final class DashboardPanelUIState {
    var maxPanelHeight: CGFloat = FloatingPanelController.absoluteMaxPanelHeight
    var measuredTopChromeHeight: CGFloat = 312
    var measuredFooterHeight: CGFloat = 42
    var measuredGroupsContentHeight: CGFloat = 0

    var isHoveringUpdateCheck: Bool = false
    var isHoveringTestAll: Bool = false
    var hoveredGroupTag: String?
    var hoveredPingGroupTag: String?
    var hoveredNodeKey: String?
    var hoveredFooterAction: String?

    var copiedProxyEnv: Bool = false
    private var copiedProxyEnvResetTask: Task<Void, Never>?

    func triggerCopiedProxyEnvFeedback() {
        copiedProxyEnv = true
        copiedProxyEnvResetTask?.cancel()
        copiedProxyEnvResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.copiedProxyEnv = false
        }
    }
}

/// Unified 3-theme floating menu bar dashboard:
/// - `.classic`: 经典仪表 · 精修版
/// - `.liquidKinetic`: 流光玻璃 · C×A 融合版
/// - `.tactileHardware`: 复古硬件 · B 精修版 (Light: Reflective Silver-Sage LCD / Dark: Obsidian OLED)
struct DashboardPanelView: View {
    @Bindable var appState: AppState
    @Bindable var uiState: DashboardPanelUIState
    let onOpenSettings: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tokens: PanelThemeTokens {
        PanelThemeTokens.resolve(
            theme: appState.panelTheme,
            colorScheme: appState.resolvedColorScheme
        )
    }

    /// Strictly enforces the 0% Idle Energy Rule: every continuous TimelineView visualizer,
    /// beacon, and orbital halo pauses whenever the panel is closed, disconnected, or Reduce Motion is on.
    private var isVisualActive: Bool {
        appState.isPanelVisible && appState.connectionState.isConnected && !reduceMotion
    }

    private var currentLayoutHeights: (groupsScrollHeight: CGFloat, panelHeight: CGFloat, isScrollable: Bool) {
        let ordered = appState.orderedGroups
        let fallbackGroups = ordered.isEmpty
            ? 56.0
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
        let _ = appState.effectiveLanguageCode
        let activeTokens = tokens
        let layout = currentLayoutHeights
        let panelShape = RoundedRectangle(cornerRadius: activeTokens.panelCornerRadius, style: .continuous)

        VStack(spacing: 0) {
            // Top chrome (all banners + theme header/controls/telemetry + groups header) — measured live
            topChromeContainer(tokens: activeTokens)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { updateTopChromeHeight(geo.size.height) }
                            .onChange(of: geo.size.height) { _, newHeight in
                                updateTopChromeHeight(newHeight)
                            }
                    }
                )

            // Collapsible Proxy Groups List (exact measured height, anti-squish per-group blocks)
            proxyGroupsList(
                tokens: activeTokens,
                scrollHeight: layout.groupsScrollHeight,
                isScrollable: layout.isScrollable
            )

            // Compact / Floating / Engraved Footer — measured live
            footerContainer(tokens: activeTokens)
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
        .foregroundStyle(activeTokens.primaryText)
        .background {
            panelBackdrop(tokens: activeTokens)
        }
        .clipShape(panelShape)
        .overlay {
            panelRimOverlay(tokens: activeTokens, shape: panelShape)
        }
        .overlay(alignment: .top) {
            if let toast = appState.toastMessage {
                FloatingToastPill(message: toast, tokens: activeTokens)
                    .padding(.top, activeTokens.isLiquid ? 10 : 8)
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82),
            value: appState.toastMessage
        )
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
        .onChange(of: appState.panelTheme) { _, _ in
            onPreferredHeightChange(currentLayoutHeights.panelHeight)
        }
        .onChange(of: appState.appLanguage) { _, _ in
            onPreferredHeightChange(currentLayoutHeights.panelHeight)
        }
        .environment(\.colorScheme, appState.resolvedColorScheme)
        .environment(\.locale, appState.effectiveLocale)
    }

    // MARK: - Height Measurements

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

    // MARK: - Panel Shell Backdrop & Rim

    @ViewBuilder
    private func panelBackdrop(tokens: PanelThemeTokens) -> some View {
        ZStack(alignment: .top) {
            tokens.panelSurfaceGradient

            if tokens.isHardware {
                HardwareBrushedMetalOverlay(isDark: tokens.isDark)
            }

            // Subtle static ambient aurora for Liquid Kinetic — dims smoothly when stopped or hidden (0% idle timer).
            if tokens.isLiquid {
                let auroraActive = appState.isPanelVisible && appState.isCoreEffectivelyRunning
                ZStack {
                    RadialGradient(
                        colors: [
                            tokens.downloadAccent.opacity(tokens.isDark ? 0.20 : 0.14),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.18, y: 0.04),
                        startRadius: 8,
                        endRadius: 190
                    )
                    RadialGradient(
                        colors: [
                            tokens.uploadAccent.opacity(tokens.isDark ? 0.17 : 0.11),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.86, y: 0.08),
                        startRadius: 6,
                        endRadius: 175
                    )
                }
                .frame(height: 190)
                .opacity(auroraActive ? 1.0 : 0.22)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: auroraActive)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func panelRimOverlay(tokens: PanelThemeTokens, shape: RoundedRectangle) -> some View {
        Group {
            switch tokens.theme {
            case .classic:
                shape.strokeBorder(
                    tokens.rimGradient,
                    lineWidth: tokens.isDark ? 1.0 : 0.6
                )

            case .liquidKinetic:
                shape.strokeBorder(
                    tokens.rimGradient,
                    lineWidth: 1.0
                )

            case .tactileHardware:
                ZStack {
                    shape.strokeBorder(tokens.chassisBorder, lineWidth: 1.1)
                    shape
                        .inset(by: 1.0)
                        .strokeBorder(tokens.rimGradient, lineWidth: 0.8)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func hairline(tokens: PanelThemeTokens) -> some View {
        Rectangle()
            .fill(tokens.hairline)
            .frame(height: 0.5)
    }

    // MARK: - Top Chrome Dispatch

    @ViewBuilder
    private func topChromeContainer(tokens: PanelThemeTokens) -> some View {
        switch tokens.theme {
        case .classic:
            VStack(spacing: 0) {
                bannersStack(tokens: tokens, insetStyle: false)
                classicHeaderAndControls(tokens: tokens)
                hairline(tokens: tokens)
                classicTelemetrySection(tokens: tokens)
                hairline(tokens: tokens)
                proxyGroupsHeader(tokens: tokens)
            }

        case .liquidKinetic:
            VStack(spacing: 8) {
                bannersStack(tokens: tokens, insetStyle: true)
                liquidHeroChamber(tokens: tokens)
                liquidControlsChamber(tokens: tokens)
                liquidTelemetryChamber(tokens: tokens)
                proxyGroupsHeader(tokens: tokens)
            }
            .padding(.top, 10)
            .padding(.bottom, 6)

        case .tactileHardware:
            VStack(spacing: 8) {
                bannersStack(tokens: tokens, insetStyle: true)
                hardwareFaceplateHeader(tokens: tokens)
                hardwareSelectorBank(tokens: tokens)
                hardwareDisplayBay(tokens: tokens)
                proxyGroupsHeader(tokens: tokens)
            }
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }

    // MARK: - Unified Status & Update Banners (All 3 Themes)

    private var hasAnyBanner: Bool {
        appState.needsEnvironmentSetup
            || appState.connectionState.errorMessage != nil
            || !appState.externalConflictPIDs.isEmpty
            || (appState.isDaemonBusy && appState.daemonOperationLabel != nil)
            || appState.pendingRemoteCoreSync != nil
            || (appState.hasCoreUpdate && appState.latestRelease != nil)
            || (appState.hasAppUpdate && appState.latestAppUpdate != nil)
    }

    @ViewBuilder
    private func bannersStack(tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        if hasAnyBanner {
            VStack(spacing: insetStyle ? 6 : 0) {
                if appState.needsEnvironmentSetup {
                    setupWizardBanner(tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if let errorMessage = appState.connectionState.errorMessage {
                    errorBanner(message: errorMessage, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if !appState.externalConflictPIDs.isEmpty {
                    conflictBanner(pids: appState.externalConflictPIDs, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if appState.isDaemonBusy, let opLabel = appState.daemonOperationLabel {
                    daemonProgressBanner(label: opLabel, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if let remoteSync = appState.pendingRemoteCoreSync {
                    cloudSyncUpdateStrip(notice: remoteSync, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if appState.hasCoreUpdate, let latest = appState.latestRelease {
                    coreUpdateStrip(latest: latest, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }

                if appState.hasAppUpdate, let appLatest = appState.latestAppUpdate {
                    appUpdateStrip(latest: appLatest, tokens: tokens, insetStyle: insetStyle)
                    if !insetStyle { hairline(tokens: tokens) }
                }
            }
            .padding(.horizontal, insetStyle ? 10 : 0)
        }
    }

    @ViewBuilder
    private func bannerFrame<Content: View>(
        tint: Color,
        tokens: PanelThemeTokens,
        insetStyle: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if insetStyle {
            let radius: CGFloat = tokens.isLiquid ? 11 : 8
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content()
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(tint.opacity(tokens.isDark ? 0.14 : 0.10), in: shape)
                .overlay(shape.strokeBorder(tint.opacity(tokens.isDark ? 0.34 : 0.28), lineWidth: 0.75))
        } else {
            content()
                .padding(.horizontal, 14)
                .padding(.vertical, 7.5)
                .background(tint.opacity(tokens.isDark ? 0.13 : 0.09))
        }
    }

    private func setupWizardBanner(tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        bannerFrame(tint: tokens.primaryAccent, tokens: tokens, insetStyle: insetStyle) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.primaryAccent)
                    Text(L10n.t("panel.banner.setup_needed"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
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
                            Text(appState.isRunningSetupWizard ? L10n.t("panel.banner.setup_initializing") : L10n.t("panel.banner.setup_button"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(
                        ThemedPillButtonStyle(
                            tokens: tokens,
                            variant: tokens.isHardware ? .hardwareOrange : .prominent,
                            cornerRadius: 6,
                            horizontalPadding: 9,
                            height: 22
                        )
                    )
                    .focusEffectDisabled()
                    .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                    Spacer()
                }
            }
        }
    }

    private func errorBanner(message: String, tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        let authIssue = appState.apiAuthIssue
        return bannerFrame(tint: tokens.dangerAccent, tokens: tokens, insetStyle: insetStyle) {
            if let authIssue {
                let authIconName: String = {
                    switch authIssue {
                    case .keychainAccessDenied, .keychainReadFailed:
                        return "key.slash.fill"
                    case .secretMismatch:
                        return "key.fill"
                    }
                }()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: authIconName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.dangerAccent)
                            .padding(.top, 1.5)
                        Text(message.isEmpty ? authIssue.bannerMessage : message)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 7) {
                        if appState.helperInstalled {
                            Button {
                                Task { await appState.repairLocalAPISecret() }
                            } label: {
                                HStack(spacing: 4) {
                                    if appState.isRepairingAPISecret {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.68)
                                            .frame(width: 10, height: 10)
                                    }
                                    Text(
                                        appState.isRepairingAPISecret
                                            ? L10n.t("panel.banner.repairing_api_secret")
                                            : L10n.t("panel.banner.repair_api_secret")
                                    )
                                    .font(.system(size: 10.5, weight: .semibold))
                                }
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    cornerRadius: 5,
                                    horizontalPadding: 9,
                                    height: 21
                                )
                            )
                            .focusEffectDisabled()
                            .disabled(appState.isRepairingAPISecret || appState.isDaemonBusy)
                        }

                        Button(L10n.t("panel.banner.reconnect")) {
                            appState.reconnect()
                        }
                        .buttonStyle(
                            ThemedPillButtonStyle(
                                tokens: tokens,
                                variant: .standard,
                                cornerRadius: 5,
                                horizontalPadding: 8,
                                height: 21
                            )
                        )
                        .font(.system(size: 10.5, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(appState.isRepairingAPISecret)

                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.dangerAccent)
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button(L10n.t("panel.banner.reconnect")) {
                        appState.reconnect()
                    }
                    .buttonStyle(
                        ThemedPillButtonStyle(
                            tokens: tokens,
                            variant: .destructive,
                            cornerRadius: 5,
                            horizontalPadding: 8,
                            height: 20
                        )
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .focusEffectDisabled()
                }
            }
        }
    }

    private func conflictBanner(pids: [Int32], tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        let pidText = pids.map(String.init).joined(separator: ", ")
        return bannerFrame(tint: tokens.warnAccent, tokens: tokens, insetStyle: insetStyle) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled.trianglebadge.exclamationmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.warnAccent)
                Text(L10n.f("panel.banner.external_conflict", pidText))
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)
                Spacer(minLength: 4)
            }
        }
    }

    private func daemonProgressBanner(label: String, tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        bannerFrame(tint: tokens.primaryAccent, tokens: tokens, insetStyle: insetStyle) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .frame(width: 12, height: 12)
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)
                Spacer()
            }
        }
    }

    private func cloudSyncUpdateStrip(
        notice: RemoteCoreSyncNotice,
        tokens: PanelThemeTokens,
        insetStyle: Bool
    ) -> some View {
        let tint = tokens.isHardware ? tokens.hardwareOrange : tokens.primaryAccent
        let relativeTime = Self.relativeSyncTimeText(from: notice.updatedAt)

        return bannerFrame(tint: tint, tokens: tokens, insetStyle: insetStyle) {
            HStack(spacing: 6) {
                Image(systemName: notice.encrypted ? "lock.icloud.fill" : "icloud.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)

                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.f("panel.banner.remote_config_title", notice.deviceName))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("\(relativeTime) · Rev #\(notice.revision)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    Task { await appState.applyRemoteCoreConfig() }
                } label: {
                    HStack(spacing: 4) {
                        if appState.isCloudSyncBusy {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                                .frame(width: 10, height: 10)
                        }
                        Text(appState.isCloudSyncBusy ? L10n.t("panel.banner.applying") : L10n.t("panel.banner.verify_and_apply"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(
                    ThemedPillButtonStyle(
                        tokens: tokens,
                        variant: tokens.isHardware ? .hardwareOrange : .prominent,
                        cornerRadius: 4,
                        horizontalPadding: 7,
                        height: 20
                    )
                )
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                Button {
                    appState.dismissPendingRemoteCoreSync()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(L10n.t("panel.banner.dismiss_sync_help"))
            }
        }
    }

    private static func relativeSyncTimeText(from date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        if elapsed < 60 { return L10n.t("common.just_now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.effectiveLocale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func coreUpdateStrip(latest: CoreReleaseInfo, tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        bannerFrame(tint: tokens.downloadAccent, tokens: tokens, insetStyle: insetStyle) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tokens.downloadAccent)
                    .frame(width: 6, height: 6)
                Text(L10n.t("panel.banner.core_update_available"))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text("v\(appState.coreVersion) → \(latest.tagName)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if appState.helperInstalled {
                    Button {
                        Task { await appState.performCoreUpdate(targetVersion: latest.tagName) }
                    } label: {
                        Text(appState.isDaemonBusy ? L10n.t("panel.banner.updating") : L10n.t("panel.banner.update_now"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(
                        ThemedPillButtonStyle(
                            tokens: tokens,
                            variant: tokens.isHardware ? .hardwareOrange : .prominent,
                            cornerRadius: 4,
                            horizontalPadding: 7,
                            height: 19
                        )
                    )
                    .focusEffectDisabled()
                    .disabled(appState.isDaemonBusy)
                }
                Button {
                    appState.openLatestReleaseNotes()
                } label: {
                    Text(L10n.t("panel.banner.release_notes"))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .foregroundStyle(appState.helperInstalled ? tokens.secondaryText : tokens.primaryAccent)
            }
        }
    }

    private func appUpdateStrip(latest: AppUpdateInfo, tokens: PanelThemeTokens, insetStyle: Bool) -> some View {
        bannerFrame(tint: tokens.warnAccent, tokens: tokens, insetStyle: insetStyle) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tokens.warnAccent)
                    .frame(width: 6, height: 6)
                Text(L10n.t("panel.banner.app_update_available"))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text("v\(appState.currentAppVersion) → \(latest.tagName)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
                        Text(L10n.t("panel.banner.update_app"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(
                        ThemedPillButtonStyle(
                            tokens: tokens,
                            variant: .hardwareOrange,
                            cornerRadius: 4,
                            horizontalPadding: 7,
                            height: 19
                        )
                    )
                    .focusEffectDisabled()
                }
                Button {
                    NSWorkspace.shared.open(latest.htmlURL)
                } label: {
                    Text(L10n.t("panel.banner.release_notes"))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .foregroundStyle(tokens.secondaryText)
            }
        }
    }

    // MARK: - Shared Segment Controls & Helpers

    private var routingSegmentItems: [ThemedSegmentItem<String>] {
        appState.clashModes.map { mode in
            ThemedSegmentItem(option: mode, title: shortModeTitle(mode))
        }
    }

    private var selectedRoutingMode: String {
        appState.clashModes.first(where: { $0.lowercased() == appState.currentClashMode.lowercased() })
            ?? appState.currentClashMode
    }

    private var takeoverSegmentItems: [ThemedSegmentItem<TakeoverMode>] {
        TakeoverMode.allCases.map { mode in
            let suffix: String? = (mode == .systemProxy && appState.takeoverMode == .systemProxy)
                ? appState.mixedInboundPort.map { ":\($0)" }
                : nil
            return ThemedSegmentItem(option: mode, title: mode.displayName, monospaceSuffix: suffix)
        }
    }

    private var primaryHeroGroup: ProxyGroup? {
        appState.orderedGroups.first(where: { !$0.isPureBuiltinGroup }) ?? appState.orderedGroups.first
    }

    private func statusDotColor(tokens: PanelThemeTokens) -> Color {
        switch appState.connectionState {
        case .connected: return tokens.goodAccent
        case .connecting: return tokens.warnAccent
        case .stopped: return tokens.stoppedAccent
        case .disconnected: return tokens.dangerAccent
        }
    }

    private var statusLabel: String {
        switch appState.connectionState {
        case .connected: return L10n.t("status.running")
        case .connecting: return L10n.t("status.connecting")
        case .stopped: return L10n.t("status.stopped")
        case .disconnected: return L10n.t("status.disconnected")
        }
    }

    private var takeoverTagText: String {
        appState.takeoverMode == .tun ? "TUN" : "PROXY"
    }

    private var coreVersionBadgeText: String? {
        appState.coreVersion == "—" ? nil : "v\(appState.coreVersion)"
    }

    private var footerStatusLabel: String {
        switch appState.connectionState {
        case .connected: return L10n.t("panel.footer.status.connected")
        case .connecting: return L10n.t("panel.footer.status.connecting")
        case .stopped: return L10n.t("panel.footer.status.stopped")
        case .disconnected: return L10n.t("panel.footer.status.disconnected")
        }
    }

    private var powerButtonHelpText: String {
        if appState.isDaemonBusy {
            return appState.daemonOperationLabel ?? L10n.t("panel.power.help.busy")
        }
        if appState.hasUnmanagedExternalConflict {
            return L10n.t("panel.power.help.conflict")
        }
        if appState.helperInstalled {
            return appState.isCoreEffectivelyRunning ? L10n.t("panel.power.help.stop") : L10n.t("panel.power.help.start")
        }
        return appState.connectionState.isConnected
            ? L10n.t("panel.power.help.install_daemon")
            : L10n.t("panel.power.help.reconnect")
    }

    private func shortModeTitle(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return L10n.t("mode.short.rule")
        case "global": return L10n.t("mode.short.global")
        case "direct": return L10n.t("mode.short.direct")
        default: return mode
        }
    }

    private func checkUpdateIconButton(tokens: PanelThemeTokens) -> some View {
        Button {
            Task { await appState.checkCoreUpdate(force: true) }
        } label: {
            Group {
                if appState.isCheckingUpdates {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.58)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(uiState.isHoveringUpdateCheck ? tokens.primaryText : tokens.tertiaryText)
                }
            }
            .frame(width: 18, height: 18)
            .background {
                if tokens.isHardware {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(uiState.isHoveringUpdateCheck ? tokens.cardHoverBackground : tokens.cardBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(tokens.chassisBorder, lineWidth: 0.7)
                        )
                } else if tokens.isLiquid {
                    Circle()
                        .fill(uiState.isHoveringUpdateCheck ? tokens.activeSegmentBackground : tokens.cardBackground)
                        .overlay(Circle().strokeBorder(tokens.cardBorder, lineWidth: 0.6))
                } else {
                    Circle()
                        .fill(uiState.isHoveringUpdateCheck ? tokens.primaryText.opacity(0.08) : Color.clear)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering in
            uiState.isHoveringUpdateCheck = hovering
        }
        .help(L10n.t("panel.help.check_core_update"))
    }

    // MARK: - Theme 1: Classic (经典仪表 · 精修版)

    private func classicHeaderAndControls(tokens: PanelThemeTokens) -> some View {
        VStack(spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 5) {
                    StatusBeaconDot(
                        color: statusDotColor(tokens: tokens),
                        isActive: isVisualActive,
                        size: 7,
                        isVisible: appState.isPanelVisible
                    )
                    .frame(width: 14, height: 14)

                    Text(statusLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    if let versionText = coreVersionBadgeText {
                        Text("· \(versionText)")
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }

                    checkUpdateIconButton(tokens: tokens)
                }

                Spacer()

                ThemedPowerControl(
                    isRunning: appState.isCoreEffectivelyRunning,
                    isBusy: appState.isDaemonBusy,
                    isVisible: appState.isPanelVisible,
                    tokens: tokens
                ) {
                    appState.handlePowerToggle()
                }
                .help(powerButtonHelpText)
            }

            VStack(spacing: 7) {
                ThemedSegmentedControl(
                    items: routingSegmentItems,
                    selected: selectedRoutingMode,
                    tokens: tokens,
                    isDisabled: !appState.connectionState.isConnected,
                    height: 26
                ) { mode in
                    appState.setClashMode(mode)
                }

                ThemedSegmentedControl(
                    items: takeoverSegmentItems,
                    selected: appState.takeoverMode,
                    tokens: tokens,
                    isDisabled: appState.isDaemonBusy || !appState.helperInstalled,
                    height: 26
                ) { mode in
                    Task { await appState.setTakeoverMode(mode) }
                }
                .help(appState.helperInstalled
                      ? L10n.t("panel.takeover.help.enabled")
                      : L10n.t("panel.takeover.help.disabled"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func classicTelemetrySection(tokens: PanelThemeTokens) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 0) {
                telemetryColumn(
                    symbol: "↓",
                    title: L10n.t("panel.metric.download"),
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.downlinkBytesPerSecond),
                    accent: tokens.downloadAccent,
                    tokens: tokens,
                    leadingInset: 0,
                    trailingInset: 8
                )
                Rectangle().fill(tokens.hairline).frame(width: 0.5, height: 28)
                telemetryColumn(
                    symbol: "↑",
                    title: L10n.t("panel.metric.upload"),
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.uplinkBytesPerSecond),
                    accent: tokens.uploadAccent,
                    tokens: tokens,
                    leadingInset: 10,
                    trailingInset: 8
                )
                Rectangle().fill(tokens.hairline).frame(width: 0.5, height: 28)
                telemetryColumn(
                    symbol: nil,
                    title: L10n.t("panel.metric.memory"),
                    formatted: SpeedSmoother.formatByteCount(appState.memoryBytes),
                    accent: tokens.memoryAccent,
                    tokens: tokens,
                    leadingInset: 10,
                    trailingInset: 0
                )
            }

            LuminousSparklineView(
                samples: appState.speedHistory,
                maxSlots: 42,
                isActive: isVisualActive,
                tokens: tokens
            )
            .frame(height: 46)

            sessionAndQuotaStack(tokens: tokens, usesDisplayPalette: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Theme 2: Liquid Kinetic (流光玻璃 · C×A 融合版)

    private func liquidHeroChamber(tokens: PanelThemeTokens) -> some View {
        ThemedSurfaceCard(tokens: tokens, horizontalPadding: 11, verticalPadding: 10) {
            VStack(spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        // Top kicker pills: status capsule + version + update button
                        HStack(spacing: 5) {
                            HStack(spacing: 4) {
                                StatusBeaconDot(
                                    color: statusDotColor(tokens: tokens),
                                    isActive: isVisualActive,
                                    size: 5.5,
                                    isVisible: appState.isPanelVisible
                                )
                                .frame(width: 11, height: 11)
                                Text(statusLabel)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(tokens.segmentWellBackground, in: Capsule(style: .continuous))
                            .overlay(Capsule(style: .continuous).strokeBorder(tokens.cardBorder, lineWidth: 0.6))

                            if let versionText = coreVersionBadgeText {
                                Text(versionText)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                            }

                            checkUpdateIconButton(tokens: tokens)
                        }

                        // Primary Hero focal line: active primary node + latency (or stopped fallback)
                        liquidHeroPrimaryReadout(tokens: tokens)
                    }

                    Spacer(minLength: 4)

                    ThemedPowerControl(
                        isRunning: appState.isCoreEffectivelyRunning,
                        isBusy: appState.isDaemonBusy,
                        isVisible: appState.isPanelVisible,
                        tokens: tokens
                    ) {
                        appState.handlePowerToggle()
                    }
                    .help(powerButtonHelpText)
                }

                // Embedded full-width live optical fiber throughput ribbon
                OpticalFiberRibbonView(
                    downlinkBytesPerSecond: appState.smoothedSpeed.downlinkBytesPerSecond,
                    uplinkBytesPerSecond: appState.smoothedSpeed.uplinkBytesPerSecond,
                    isActive: isVisualActive,
                    tokens: tokens,
                    height: 7,
                    isSubtle: false
                )
            }
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func liquidHeroPrimaryReadout(tokens: PanelThemeTokens) -> some View {
        if appState.connectionState.isConnected, let group = primaryHeroGroup {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group.selected)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let delay = group.selectedDelay {
                    Text("\(delay) ms")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(tokens.latencyColor(for: delay))
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text(group.tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                        .lineLimit(1)
                }
            }
        } else {
            let fallbackText: String = {
                switch appState.connectionState {
                case .stopped: return L10n.t("panel.hero.stopped")
                case .connecting: return L10n.t("panel.hero.connecting")
                case .disconnected: return L10n.t("panel.hero.disconnected")
                case .connected: return L10n.t("panel.hero.ready")
                }
            }()
            Text(fallbackText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
        }
    }

    private func liquidControlsChamber(tokens: PanelThemeTokens) -> some View {
        ThemedSurfaceCard(tokens: tokens, horizontalPadding: 11, verticalPadding: 9) {
            VStack(spacing: 7) {
                ThemedSegmentedControl(
                    items: routingSegmentItems,
                    selected: selectedRoutingMode,
                    tokens: tokens,
                    isDisabled: !appState.connectionState.isConnected,
                    height: 26
                ) { mode in
                    appState.setClashMode(mode)
                }

                ThemedSegmentedControl(
                    items: takeoverSegmentItems,
                    selected: appState.takeoverMode,
                    tokens: tokens,
                    isDisabled: appState.isDaemonBusy || !appState.helperInstalled,
                    height: 26
                ) { mode in
                    Task { await appState.setTakeoverMode(mode) }
                }
                .help(appState.helperInstalled
                      ? L10n.t("panel.takeover.help.enabled")
                      : L10n.t("panel.takeover.help.disabled"))
            }
        }
        .padding(.horizontal, 10)
    }

    private func liquidTelemetryChamber(tokens: PanelThemeTokens) -> some View {
        ThemedSurfaceCard(tokens: tokens, horizontalPadding: 11, verticalPadding: 10) {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    liquidMetricCell(
                        symbol: "↓",
                        title: L10n.t("panel.metric.download"),
                        formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.downlinkBytesPerSecond),
                        accent: tokens.downloadAccent,
                        tokens: tokens
                    )
                    liquidMetricCell(
                        symbol: "↑",
                        title: L10n.t("panel.metric.upload"),
                        formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.uplinkBytesPerSecond),
                        accent: tokens.uploadAccent,
                        tokens: tokens
                    )
                    liquidMetricCell(
                        symbol: nil,
                        title: L10n.t("panel.metric.memory"),
                        formatted: SpeedSmoother.formatByteCount(appState.memoryBytes),
                        accent: tokens.memoryAccent,
                        tokens: tokens
                    )
                }

                LuminousSparklineView(
                    samples: appState.speedHistory,
                    maxSlots: 42,
                    isActive: isVisualActive,
                    tokens: tokens
                )
                .frame(height: 48)

                sessionAndQuotaStack(tokens: tokens, usesDisplayPalette: false)
            }
        }
        .padding(.horizontal, 10)
    }

    private func liquidMetricCell(
        symbol: String?,
        title: String,
        formatted: String,
        accent: Color,
        tokens: PanelThemeTokens
    ) -> some View {
        let parts = splitMetricValueAndUnit(formatted)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let symbol {
                    Text(symbol)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(accent)
                        .shadow(color: accent.opacity(0.45), radius: 2)
                } else {
                    Circle()
                        .fill(accent)
                        .frame(width: 5, height: 5)
                        .shadow(color: accent.opacity(0.55), radius: 2)
                }
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.number)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tokens.primaryText)
                if !parts.unit.isEmpty {
                    Text(parts.unit)
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.80)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Theme 3: Tactile Hardware (复古硬件 · B 精修版)

    private func hardwareFaceplateHeader(tokens: PanelThemeTokens) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    let revText = appState.coreVersion == "—" ? "STANDBY" : "REV v\(appState.coreVersion)"
                    Text("SB-CORE // \(revText)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(0.7)
                        .foregroundStyle(tokens.secondaryText)
                        .lineLimit(1)

                    checkUpdateIconButton(tokens: tokens)
                }

                HStack(spacing: 6) {
                    // Machined status LED
                    Circle()
                        .fill(statusDotColor(tokens: tokens))
                        .frame(width: 7, height: 7)
                        .shadow(
                            color: appState.connectionState.isConnected
                                ? statusDotColor(tokens: tokens).opacity(tokens.isDark ? 0.85 : 0.55)
                                : .clear,
                            radius: 3
                        )

                    Text(statusLabel)
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tokens.primaryText)

                    Text(takeoverTagText)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(tokens.hardwareOrange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(tokens.recessedWell, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(tokens.chassisBorder, lineWidth: 0.7)
                        )
                }
            }

            Spacer(minLength: 4)

            ThemedPowerControl(
                isRunning: appState.isCoreEffectivelyRunning,
                isBusy: appState.isDaemonBusy,
                isVisible: appState.isPanelVisible,
                tokens: tokens
            ) {
                appState.handlePowerToggle()
            }
            .help(powerButtonHelpText)
        }
        .padding(.horizontal, 12)
    }

    private func hardwareSelectorBank(tokens: PanelThemeTokens) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("ROUTE")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 42, alignment: .leading)

                ThemedSegmentedControl(
                    items: routingSegmentItems,
                    selected: selectedRoutingMode,
                    tokens: tokens,
                    isDisabled: !appState.connectionState.isConnected,
                    height: 27
                ) { mode in
                    appState.setClashMode(mode)
                }
            }

            HStack(spacing: 8) {
                Text("LINK")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 42, alignment: .leading)

                ThemedSegmentedControl(
                    items: takeoverSegmentItems,
                    selected: appState.takeoverMode,
                    tokens: tokens,
                    isDisabled: appState.isDaemonBusy || !appState.helperInstalled,
                    height: 27
                ) { mode in
                    Task { await appState.setTakeoverMode(mode) }
                }
                .help(appState.helperInstalled
                      ? L10n.t("panel.takeover.help.enabled")
                      : L10n.t("panel.takeover.help.disabled"))
            }
        }
        .padding(.horizontal, 12)
    }

    /// Unified Recessed Instrument Display Bay:
    /// Light Mode = Silver-Sage Reflective LCD (#DDE0D8 -> #E4E6DF -> #DADCD4, ZERO black hole)
    /// Dark Mode = Obsidian OLED (#08090B)
    private func hardwareDisplayBay(tokens: PanelThemeTokens) -> some View {
        let bayShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let quotas = appState.availableQuotaSnapshots
        let showQuotas = appState.showQuotaBars && !quotas.isEmpty
        let showSession = appState.showSessionTraffic

        return VStack(spacing: 8) {
            // RX DOWN | TX UP | MEM monospaced instrument readouts
            HStack(spacing: 0) {
                hardwareDisplayMetric(
                    label: "RX DOWN",
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.downlinkBytesPerSecond),
                    accent: tokens.downloadAccent,
                    tokens: tokens
                )
                Rectangle().fill(tokens.displayUnlitCell).frame(width: 1, height: 24)
                hardwareDisplayMetric(
                    label: "TX UP",
                    formatted: SpeedSmoother.formatPanelRate(appState.smoothedSpeed.uplinkBytesPerSecond),
                    accent: tokens.uploadAccent,
                    tokens: tokens
                )
                .padding(.leading, 8)
                Rectangle().fill(tokens.displayUnlitCell).frame(width: 1, height: 24)
                hardwareDisplayMetric(
                    label: "MEM",
                    formatted: SpeedSmoother.formatByteCount(appState.memoryBytes),
                    accent: tokens.memoryAccent,
                    tokens: tokens
                )
                .padding(.leading, 8)
            }

            // 32-Slot Hardware Spectrum Scope + Braun Signal Orange peak-hold envelope
            HardwareSpectrumScopeView(
                samples: appState.speedHistory,
                maxSlots: 32,
                isActive: isVisualActive,
                tokens: tokens
            )
            .frame(height: 54)

            if showSession || showQuotas {
                // Subtle dashed LCD/OLED divider
                Canvas { ctx, size in
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height * 0.5))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
                    ctx.stroke(
                        path,
                        with: .color(tokens.displayUnlitCell),
                        style: StrokeStyle(lineWidth: 0.8, dash: [3, 3])
                    )
                }
                .frame(height: 2)

                // 24-cell segmented hardware gauges for Session & Multi-VPS Quotas
                sessionAndQuotaStack(tokens: tokens, usesDisplayPalette: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(tokens.displaySurfaceGradient, in: bayShape)
        .overlay(
            HardwareDisplaySheenOverlay(isDark: tokens.isDark)
                .clipShape(bayShape)
        )
        .overlay(bayShape.strokeBorder(tokens.displayBorder, lineWidth: 1.0))
        .overlay(
            bayShape
                .inset(by: 0.9)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.black.opacity(tokens.isDark ? 0.52 : 0.13), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 1.0
                )
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 10)
    }

    private func hardwareDisplayMetric(
        label: String,
        formatted: String,
        accent: Color,
        tokens: PanelThemeTokens
    ) -> some View {
        let parts = splitMetricValueAndUnit(formatted)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(accent)
                    .frame(width: 4, height: 6)
                Text(label)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(tokens.displayMutedText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.number)
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tokens.displayPrimaryText)
                if !parts.unit.isEmpty {
                    Text(parts.unit)
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(tokens.displayMutedText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.80)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 6)
    }

    // MARK: - Shared Telemetry Column & Session / Quota Bars

    private func telemetryColumn(
        symbol: String?,
        title: String,
        formatted: String,
        accent: Color,
        tokens: PanelThemeTokens,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) -> some View {
        let parts = splitMetricValueAndUnit(formatted)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3.5) {
                if let symbol {
                    Text(symbol)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(accent)
                } else {
                    Circle()
                        .fill(accent)
                        .frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.secondaryText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.number)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tokens.primaryText)
                if !parts.unit.isEmpty {
                    Text(parts.unit)
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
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

    @ViewBuilder
    private func sessionAndQuotaStack(tokens: PanelThemeTokens, usesDisplayPalette: Bool) -> some View {
        let quotas = appState.availableQuotaSnapshots
        let showQuotas = appState.showQuotaBars && !quotas.isEmpty
        let showSession = appState.showSessionTraffic

        if showSession || showQuotas {
            VStack(spacing: 7) {
                if showSession {
                    sessionTrafficRow(tokens: tokens, usesDisplayPalette: usesDisplayPalette)
                }
                if showQuotas {
                    VStack(spacing: 6) {
                        ForEach(quotas) { snapshot in
                            if let quota = snapshot.quota {
                                singleCompactQuotaRow(
                                    name: snapshot.sourceName,
                                    quota: quota,
                                    tokens: tokens,
                                    usesDisplayPalette: usesDisplayPalette
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func sessionTrafficRow(tokens: PanelThemeTokens, usesDisplayPalette: Bool) -> some View {
        let downBytes = max(0, appState.downlinkTotalBytes)
        let upBytes = max(0, appState.uplinkTotalBytes)
        let total = Double(downBytes + upBytes)
        let downRatio = total > 0 ? Double(downBytes) / total : 0.0
        let upRatio = total > 0 ? Double(upBytes) / total : 0.0
        let labelColor = usesDisplayPalette ? tokens.displayMutedText : tokens.secondaryText

        return VStack(spacing: 4) {
            HStack {
                Text(usesDisplayPalette ? "SESSION" : L10n.t("panel.session_traffic"))
                    .font(
                        usesDisplayPalette
                            ? .system(size: 9, weight: .bold, design: .monospaced)
                            : .system(size: 10.5, weight: .medium)
                    )
                    .foregroundStyle(labelColor)
                Spacer()
                Text("↓ \(SpeedSmoother.formatByteCount(UInt64(downBytes)))  ·  ↑ \(SpeedSmoother.formatByteCount(UInt64(upBytes)))")
                    .font(.system(size: usesDisplayPalette ? 9.5 : 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(usesDisplayPalette ? tokens.displayPrimaryText : tokens.secondaryText)
            }

            ThemedMeterBar(
                primaryRatio: downRatio,
                secondaryRatio: upRatio,
                primaryColor: tokens.downloadAccent.opacity(0.90),
                secondaryColor: tokens.uploadAccent.opacity(0.90),
                tokens: tokens,
                height: usesDisplayPalette ? 6 : 4,
                segmentCount: 24,
                usesDisplaySurfacePalette: usesDisplayPalette
            )
        }
    }

    private func singleCompactQuotaRow(
        name: String,
        quota: SubscriptionQuotaInfo,
        tokens: PanelThemeTokens,
        usesDisplayPalette: Bool
    ) -> some View {
        let ratio = min(1.0, max(0.0, quota.usageRatio))
        let percent = Int(round(ratio * 100.0))
        let expirySuffix: String
        if let days = quota.remainingDays() {
            expirySuffix = days > 0 ? L10n.f("panel.quota.days_left", days) : L10n.t("panel.quota.expired")
        } else {
            expirySuffix = ""
        }
        let labelColor = usesDisplayPalette ? tokens.displayMutedText : tokens.secondaryText

        return VStack(spacing: 3.5) {
            HStack(spacing: 4) {
                Text("\(name)\(expirySuffix)")
                    .font(
                        usesDisplayPalette
                            ? .system(size: 9.5, weight: .semibold, design: .monospaced)
                            : .system(size: 10.5, weight: .medium)
                    )
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(quota.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(quota.totalBytes)) (\(percent)%)")
                    .font(.system(size: usesDisplayPalette ? 9.5 : 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(usesDisplayPalette ? tokens.displayPrimaryText : tokens.secondaryText)
                    .lineLimit(1)
            }

            ThemedMeterBar(
                value: ratio,
                tokens: tokens,
                height: usesDisplayPalette ? 6 : 4,
                segmentCount: 24,
                usesDisplaySurfacePalette: usesDisplayPalette
            )
        }
    }

    // MARK: - Outbound Groups Header + 「全部测速」

    private var canTriggerTestAll: Bool {
        guard appState.connectionState.isConnected else { return false }
        return appState.orderedGroups.contains { $0.canURLTest && !appState.testingGroupTags.contains($0.tag) }
    }

    private func proxyGroupsHeader(tokens: PanelThemeTokens) -> some View {
        let ordered = appState.orderedGroups
        let isAnyTesting = !appState.testingGroupTags.isEmpty
        let titleText = tokens.isHardware ? "PATCH BAY // OUTBOUNDS" : L10n.t("panel.groups.header")
        let countText = tokens.isHardware
            ? "\(ordered.count) CH · \(appState.connectionsOut) CONN"
            : L10n.f("panel.groups.count", ordered.count, Int(appState.connectionsOut))

        return HStack(spacing: 6) {
            Text(titleText)
                .font(
                    tokens.isHardware
                        ? .system(size: 9.5, weight: .bold, design: .monospaced)
                        : .system(size: 10.5, weight: .semibold)
                )
                .tracking(tokens.isHardware ? 0.6 : 0)
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text(countText)
                .font(.system(size: 9.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(tokens.tertiaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Button {
                appState.urlTestAllGroups()
            } label: {
                HStack(spacing: 3.5) {
                    if isAnyTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.52)
                            .frame(width: 9, height: 9)
                    } else {
                        Image(systemName: "bolt.horizontal.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(tokens.isHardware ? tokens.hardwareOrange : tokens.downloadAccent)
                    }
                    Text(L10n.t("panel.groups.test_all"))
                        .font(.system(size: 9.5, weight: .semibold))
                }
            }
            .buttonStyle(
                ThemedPillButtonStyle(
                    tokens: tokens,
                    variant: .standard,
                    isHovered: uiState.isHoveringTestAll,
                    cornerRadius: tokens.isLiquid ? 6 : 5,
                    horizontalPadding: 6,
                    height: 19
                )
            )
            .focusEffectDisabled()
            .disabled(!canTriggerTestAll)
            .opacity(canTriggerTestAll ? 1.0 : 0.48)
            .onHover { over in
                uiState.isHoveringTestAll = over
            }
            .help(L10n.t("panel.groups.test_all.help"))
        }
        .padding(.horizontal, tokens.theme == .classic ? 14 : 12)
        .padding(.top, tokens.theme == .classic ? 9 : 2)
        .padding(.bottom, tokens.theme == .classic ? 6 : 0)
    }

    // MARK: - Outbound Groups List (Anti-Squish ScrollView)

    private func proxyGroupsList(
        tokens: PanelThemeTokens,
        scrollHeight: CGFloat,
        isScrollable: Bool
    ) -> some View {
        let ordered = appState.orderedGroups
        let isCardLayout = tokens.isLiquid || tokens.isHardware

        return Group {
            if ordered.isEmpty {
                HStack {
                    Spacer()
                    Text(emptyGroupsPlaceholderText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(tokens.secondaryText)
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
                    VStack(spacing: isCardLayout ? 6 : 0) {
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, group in
                            proxyGroupBlock(group, tokens: tokens)
                                // Critical anti-squish guard: expanding one group NEVER compresses sibling groups!
                                .fixedSize(horizontal: false, vertical: true)

                            if !isCardLayout && index < ordered.count - 1 {
                                hairline(tokens: tokens)
                            }
                        }
                    }
                    .padding(.horizontal, isCardLayout ? 10 : 0)
                    .padding(.bottom, isCardLayout ? 8 : 0)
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
            return L10n.t("panel.groups.empty_disconnected")
        }
        if !appState.groups.isEmpty && appState.orderedGroups.isEmpty {
            return L10n.t("panel.groups.empty_all_hidden")
        }
        return L10n.t("panel.groups.empty_none")
    }

    @ViewBuilder
    private func proxyGroupBlock(_ group: ProxyGroup, tokens: PanelThemeTokens) -> some View {
        let isExpanded = appState.expandedGroupTags.contains(group.tag)
        let isTesting = appState.testingGroupTags.contains(group.tag)
        let isHovered = uiState.hoveredGroupTag == group.tag

        switch tokens.theme {
        case .classic:
            classicGroupBlock(
                group: group,
                isExpanded: isExpanded,
                isTesting: isTesting,
                isHovered: isHovered,
                tokens: tokens
            )

        case .liquidKinetic:
            liquidGroupCard(
                group: group,
                isExpanded: isExpanded,
                isTesting: isTesting,
                isHovered: isHovered,
                tokens: tokens
            )

        case .tactileHardware:
            hardwareGroupModule(
                group: group,
                isExpanded: isExpanded,
                isTesting: isTesting,
                isHovered: isHovered,
                tokens: tokens
            )
        }
    }

    private func classicGroupBlock(
        group: ProxyGroup,
        isExpanded: Bool,
        isTesting: Bool,
        isHovered: Bool,
        tokens: PanelThemeTokens
    ) -> some View {
        VStack(spacing: 0) {
            groupHeaderRow(
                group: group,
                isExpanded: isExpanded,
                isTesting: isTesting,
                tokens: tokens
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .background(isHovered ? tokens.primaryText.opacity(tokens.isDark ? 0.05 : 0.035) : Color.clear)
            .overlay {
                PingSweepOverlay(
                    isTesting: isTesting,
                    isVisible: appState.isPanelVisible,
                    tokens: tokens,
                    cornerRadius: 0
                )
            }
            .onHover { over in
                uiState.hoveredGroupTag = over ? group.tag : (uiState.hoveredGroupTag == group.tag ? nil : uiState.hoveredGroupTag)
            }

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(group.items) { item in
                        nodeRow(group: group, item: item, tokens: tokens)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private func liquidGroupCard(
        group: ProxyGroup,
        isExpanded: Bool,
        isTesting: Bool,
        isHovered: Bool,
        tokens: PanelThemeTokens
    ) -> some View {
        ThemedSurfaceCard(
            tokens: tokens,
            horizontalPadding: 10,
            verticalPadding: 8,
            isHovered: isHovered && !isExpanded
        ) {
            VStack(spacing: 0) {
                groupHeaderRow(
                    group: group,
                    isExpanded: isExpanded,
                    isTesting: isTesting,
                    tokens: tokens
                )

                if isExpanded {
                    hairline(tokens: tokens)
                        .padding(.vertical, 6)

                    VStack(spacing: 2.5) {
                        ForEach(group.items) { item in
                            nodeRow(group: group, item: item, tokens: tokens)
                        }
                    }
                }
            }
        }
        .overlay {
            PingSweepOverlay(
                isTesting: isTesting,
                isVisible: appState.isPanelVisible,
                tokens: tokens,
                cornerRadius: tokens.cardCornerRadius
            )
        }
        .onHover { over in
            uiState.hoveredGroupTag = over ? group.tag : (uiState.hoveredGroupTag == group.tag ? nil : uiState.hoveredGroupTag)
        }
    }

    private func hardwareGroupModule(
        group: ProxyGroup,
        isExpanded: Bool,
        isTesting: Bool,
        isHovered: Bool,
        tokens: PanelThemeTokens
    ) -> some View {
        let drawerShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        return ThemedSurfaceCard(
            tokens: tokens,
            horizontalPadding: 10,
            verticalPadding: 7.5,
            isHovered: isHovered && !isExpanded
        ) {
            VStack(spacing: 0) {
                groupHeaderRow(
                    group: group,
                    isExpanded: isExpanded,
                    isTesting: isTesting,
                    tokens: tokens
                )

                if isExpanded {
                    VStack(spacing: 2) {
                        ForEach(group.items) { item in
                            nodeRow(group: group, item: item, tokens: tokens)
                        }
                    }
                    .padding(5)
                    .background(tokens.recessedWell, in: drawerShape)
                    .overlay(drawerShape.strokeBorder(tokens.chassisBorder, lineWidth: 0.75))
                    .padding(.top, 7)
                }
            }
        }
        .overlay {
            PingSweepOverlay(
                isTesting: isTesting,
                isVisible: appState.isPanelVisible,
                tokens: tokens,
                cornerRadius: tokens.cardCornerRadius
            )
        }
        .onHover { over in
            uiState.hoveredGroupTag = over ? group.tag : (uiState.hoveredGroupTag == group.tag ? nil : uiState.hoveredGroupTag)
        }
    }

    private func groupHeaderRow(
        group: ProxyGroup,
        isExpanded: Bool,
        isTesting: Bool,
        tokens: PanelThemeTokens
    ) -> some View {
        HStack(spacing: 6) {
            Button {
                if reduceMotion {
                    appState.toggleGroupExpanded(group.tag)
                } else {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        appState.toggleGroupExpanded(group.tag)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(tokens.secondaryText)
                        .frame(width: 10)

                    Text(group.tag)
                        .font(
                            tokens.isHardware
                                ? .system(size: 11.5, weight: .bold, design: .monospaced)
                                : .system(size: 12, weight: .semibold)
                        )
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)

                    if group.isSelectedNestedGroup {
                        Text("→ \(group.selected)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text(group.selected)
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    if let delay = group.selectedDelay {
                        Text("\(delay) ms")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(tokens.latencyColor(for: delay))
                            .frame(minWidth: 40, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()

            // Fixed trailing PING column so rows stay razor-aligned across testable and builtin groups
            if group.canURLTest {
                Button {
                    appState.urlTest(groupTag: group.tag)
                } label: {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.58)
                            .frame(width: 24, height: 14)
                    } else {
                        Text("PING")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    }
                }
                .buttonStyle(
                    ThemedPillButtonStyle(
                        tokens: tokens,
                        variant: tokens.isHardware ? .hardwareOrange : .standard,
                        isHovered: uiState.hoveredPingGroupTag == group.tag,
                        cornerRadius: tokens.isLiquid ? 5 : 4,
                        horizontalPadding: 6,
                        height: 18
                    )
                )
                .frame(minWidth: 38, alignment: .trailing)
                .focusEffectDisabled()
                .disabled(isTesting || !appState.connectionState.isConnected)
                .onHover { over in
                    uiState.hoveredPingGroupTag = over ? group.tag : (uiState.hoveredPingGroupTag == group.tag ? nil : uiState.hoveredPingGroupTag)
                }
                .help(L10n.t("panel.groups.ping.help"))
            } else {
                Color.clear
                    .frame(width: 38, height: 18)
            }
        }
    }

    // MARK: - Outbound Node Row (Theme-Specific Active Indicators & Latency Meter)

    private func nodeRow(group: ProxyGroup, item: ProxyGroupItem, tokens: PanelThemeTokens) -> some View {
        let isSelected = item.tag == group.selected
        let nodeKey = "\(group.tag)::\(item.tag)"
        let isHovered = group.selectable && uiState.hoveredNodeKey == nodeKey
        let rowShape = RoundedRectangle(cornerRadius: tokens.isLiquid ? 7 : 5, style: .continuous)

        return Button {
            guard group.selectable else { return }
            appState.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
        } label: {
            HStack(spacing: 7) {
                // Theme-specific active selection marker
                nodeSelectionMarker(isSelected: isSelected, tokens: tokens)

                Text(item.isNestedGroup ? "→ \(item.tag)" : item.tag)
                    .font(
                        tokens.isHardware
                            ? .system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced)
                            : .system(size: 11.5, weight: isSelected ? .semibold : .regular)
                    )
                    .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if item.isBuiltinNonProxy {
                    Text(builtinOutboundLabel(item.type))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(minWidth: 40, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                } else if item.urlTestDelay > 0 {
                    nodeLatencyIndicator(delay: item.urlTestDelay, tokens: tokens)

                    Text("\(item.urlTestDelay) ms")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(tokens.latencyColor(for: item.urlTestDelay))
                        .frame(minWidth: 40, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text("—")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(tokens.tertiaryText)
                        .frame(minWidth: 40, alignment: .trailing)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(nodeRowBackground(isSelected: isSelected, isHovered: isHovered, tokens: tokens), in: rowShape)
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

    @ViewBuilder
    private func nodeSelectionMarker(isSelected: Bool, tokens: PanelThemeTokens) -> some View {
        switch tokens.theme {
        case .classic:
            Circle()
                .fill(isSelected ? tokens.downloadAccent : Color.clear)
                .overlay(
                    Circle().stroke(
                        isSelected ? tokens.downloadAccent : tokens.primaryText.opacity(0.22),
                        lineWidth: 1
                    )
                )
                .frame(width: 6.5, height: 6.5)

        case .liquidKinetic:
            // Left cyan -> violet gradient active bar
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(
                    isSelected
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [tokens.downloadAccent, tokens.uploadAccent],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        : AnyShapeStyle(tokens.primaryText.opacity(0.14))
                )
                .frame(width: 3, height: isSelected ? 14 : 6)
                .shadow(color: isSelected ? tokens.downloadAccent.opacity(0.55) : .clear, radius: 2.5)

        case .tactileHardware:
            // Left Signal Orange active bar
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(isSelected ? tokens.hardwareOrange : tokens.displayUnlitCell)
                .frame(width: 3, height: isSelected ? 13 : 6)
                .shadow(color: isSelected ? tokens.hardwareOrange.opacity(0.65) : .clear, radius: 2)
        }
    }

    @ViewBuilder
    private func nodeLatencyIndicator(delay: Int32, tokens: PanelThemeTokens) -> some View {
        let ratio = LatencyRating.barFraction(for: delay)
        let color = tokens.latencyColor(for: delay)

        if tokens.isHardware {
            // 5-tick mini hardware latency meter
            let litTicks = max(1, min(5, Int((ratio * 5.0).rounded(.toNearestOrAwayFromZero))))
            HStack(spacing: 1.5) {
                ForEach(0..<5, id: \.self) { tick in
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                        .fill(tick < litTicks ? color : tokens.displayUnlitCell)
                        .frame(width: 3.5, height: 5 + CGFloat(tick) * 0.9)
                }
            }
            .frame(width: 24, alignment: .trailing)
        } else {
            ZStack(alignment: .leading) {
                Capsule().fill(tokens.primaryText.opacity(tokens.isDark ? 0.12 : 0.08))
                Capsule()
                    .fill(color)
                    .frame(width: 26 * ratio)
            }
            .frame(width: 26, height: 3)
        }
    }

    private func nodeRowBackground(isSelected: Bool, isHovered: Bool, tokens: PanelThemeTokens) -> Color {
        if isSelected {
            if tokens.isHardware {
                return tokens.hardwareOrange.opacity(tokens.isDark ? 0.16 : 0.11)
            }
            return tokens.downloadAccent.opacity(tokens.isDark ? 0.15 : 0.10)
        }
        if isHovered {
            return tokens.primaryText.opacity(tokens.isDark ? 0.06 : 0.045)
        }
        return .clear
    }

    private func builtinOutboundLabel(_ type: String) -> String {
        switch type.lowercased() {
        case "direct": return L10n.t("panel.outbound.direct")
        case "block", "reject": return L10n.t("panel.outbound.block")
        case "dns": return "DNS"
        default: return type
        }
    }

    // MARK: - Footer (Classic / Floating Glass / Engraved Hardware Plate)

    @ViewBuilder
    private func footerContainer(tokens: PanelThemeTokens) -> some View {
        switch tokens.theme {
        case .classic:
            VStack(spacing: 0) {
                hairline(tokens: tokens)
                footerActionRow(tokens: tokens)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
            .background(tokens.footerBackground)

        case .liquidKinetic:
            ThemedSurfaceCard(tokens: tokens, cornerRadius: 12, horizontalPadding: 10, verticalPadding: 7.5) {
                footerActionRow(tokens: tokens)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

        case .tactileHardware:
            VStack(spacing: 0) {
                Rectangle()
                    .fill(tokens.chassisBorder)
                    .frame(height: 0.9)
                footerActionRow(tokens: tokens)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
            }
            .background(tokens.footerBackground)
        }
    }

    private func footerActionRow(tokens: PanelThemeTokens) -> some View {
        let dashTitle = L10n.t("panel.footer.dashboard")
        let envTitle = uiState.copiedProxyEnv
            ? L10n.t("panel.footer.copied")
            : L10n.t("panel.footer.proxy_env")

        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor(tokens: tokens))
                    .frame(width: 5.5, height: 5.5)
                Text(footerStatusLabel)
                    .font(
                        tokens.isHardware
                            ? .system(size: 10, weight: .semibold, design: .monospaced)
                            : .system(size: 10.5, weight: .medium)
                    )
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .contentShape(Rectangle())
            .help(L10n.f("panel.footer.endpoint_help", appState.endpointHostPortDisplay))
            .layoutPriority(1)

            Spacer(minLength: 4)

            Button {
                appState.openOfficialDashboard()
            } label: {
                Text(dashTitle)
                    .font(
                        tokens.isHardware
                            ? .system(size: 9.5, weight: .semibold, design: .monospaced)
                            : .system(size: 10.5, weight: .medium)
                    )
            }
            .buttonStyle(
                ThemedPillButtonStyle(
                    tokens: tokens,
                    variant: .standard,
                    isHovered: uiState.hoveredFooterAction == "dashboard",
                    cornerRadius: tokens.isLiquid ? 6 : 5,
                    horizontalPadding: 7,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "dashboard" : (uiState.hoveredFooterAction == "dashboard" ? nil : uiState.hoveredFooterAction)
            }
            .help(L10n.t("panel.footer.dashboard.help"))

            Button {
                appState.copyProxyEnvToPasteboard()
                uiState.triggerCopiedProxyEnvFeedback()
            } label: {
                Text(envTitle)
                    .font(
                        tokens.isHardware
                            ? .system(size: 9.5, weight: .semibold, design: .monospaced)
                            : .system(size: 10.5, weight: uiState.copiedProxyEnv ? .semibold : .medium)
                    )
            }
            .buttonStyle(
                ThemedPillButtonStyle(
                    tokens: tokens,
                    variant: uiState.copiedProxyEnv ? .prominent : .standard,
                    isHovered: uiState.hoveredFooterAction == "proxyenv",
                    cornerRadius: tokens.isLiquid ? 6 : 5,
                    horizontalPadding: 7,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "proxyenv" : (uiState.hoveredFooterAction == "proxyenv" ? nil : uiState.hoveredFooterAction)
            }
            .help(L10n.t("panel.footer.proxy_env.help"))

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
            }
            .buttonStyle(
                ThemedPillButtonStyle(
                    tokens: tokens,
                    variant: .standard,
                    isHovered: uiState.hoveredFooterAction == "settings",
                    cornerRadius: tokens.isLiquid ? 6 : 5,
                    horizontalPadding: 5,
                    height: 22
                )
            )
            .focusEffectDisabled()
            .onHover { over in
                uiState.hoveredFooterAction = over ? "settings" : (uiState.hoveredFooterAction == "settings" ? nil : uiState.hoveredFooterAction)
            }
            .help(L10n.t("panel.footer.settings.help"))
        }
    }
}
