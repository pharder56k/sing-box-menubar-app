import AppKit
import SingBoxCore
import SwiftUI

/// Unified Top-Down 4-Tab Bento Settings Control Center supporting all 3 themes
/// (`.classic`, `.liquidKinetic`, `.tactileHardware`) × Light & Dark with 100%
/// identical layout geometry and 100% feature parity.
struct SettingsView: View {
    @Bindable var appState: AppState
    @Bindable var draft: SettingsDraftModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabNamespace

    private let installDaemonCommand = "sudo ./scripts/install-daemon.sh"

    private var tokens: PanelThemeTokens {
        PanelThemeTokens.resolve(
            theme: appState.panelTheme,
            colorScheme: appState.resolvedColorScheme
        )
    }

    private var appUpdateButtonTitle: String {
        if appState.isAppUpdating {
            return appState.appUpdateProgressText ?? "更新中…"
        }
        return "立即更新"
    }

    var body: some View {
        let activeTokens = tokens

        VStack(spacing: 0) {
            topChromeHeader(tokens: activeTokens)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    switch draft.selectedTab {
                    case .general:
                        generalTab(tokens: activeTokens)
                    case .connection:
                        connectionTab(tokens: activeTokens)
                    case .core:
                        coreAndUpdatesTab(tokens: activeTokens)
                    case .subscription:
                        subscriptionTab(tokens: activeTokens)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 720, minHeight: 580)
        .foregroundStyle(activeTokens.primaryText)
        .background {
            settingsWindowBackdrop(tokens: activeTokens)
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.colorScheme, appState.resolvedColorScheme)
    }

    // MARK: - Window Backdrop & Unified Top Chrome Header

    @ViewBuilder
    private func settingsWindowBackdrop(tokens: PanelThemeTokens) -> some View {
        ZStack(alignment: .top) {
            tokens.settingsBackground

            if tokens.isLiquid {
                ZStack {
                    RadialGradient(
                        colors: [
                            tokens.downloadAccent.opacity(tokens.isDark ? 0.16 : 0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.16, y: 0.0),
                        startRadius: 12,
                        endRadius: 340
                    )
                    RadialGradient(
                        colors: [
                            tokens.uploadAccent.opacity(tokens.isDark ? 0.14 : 0.09),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.85, y: 0.04),
                        startRadius: 12,
                        endRadius: 310
                    )
                }
                .frame(height: 220)
                .allowsHitTesting(false)
            }
        }
    }

    private func topChromeHeader(tokens: PanelThemeTokens) -> some View {
        VStack(spacing: 0) {
            // Row 1: Traffic-light-safe leading inset (76pt) + Brand + Live Status Capsule
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(tokens.primaryAccent.opacity(tokens.isDark ? 0.18 : 0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .strokeBorder(tokens.primaryAccent.opacity(0.35), lineWidth: 0.75)
                            )
                            .frame(width: 24, height: 24)
                        Image(systemName: "hexagon.fill")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(tokens.primaryAccent)
                    }

                    Text("SingBoxMenuBar 偏好设置")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)

                    Text("v\(appState.currentAppVersion)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(tokens.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tokens.segmentWellBackground, in: Capsule(style: .continuous))
                }

                Spacer(minLength: 8)

                liveHeaderStatusCapsule(tokens: tokens)
            }
            .padding(.leading, 76)
            .padding(.trailing, 18)
            .padding(.top, 11)
            .padding(.bottom, 10)

            // Row 2: Full-Width 4-Tab Segmented Navigation Rail
            settingsTabNavigationRail(tokens: tokens)
                .padding(.horizontal, 18)
                .padding(.bottom, tokens.isLiquid ? 10 : 12)

            // Bottom edge separator or 6pt OpticalFiberRibbon in Liquid Kinetic
            if tokens.isLiquid {
                OpticalFiberRibbonView(
                    downlinkBytesPerSecond: appState.smoothedSpeed.downlinkBytesPerSecond,
                    uplinkBytesPerSecond: appState.smoothedSpeed.uplinkBytesPerSecond,
                    isActive: appState.connectionState.isConnected && !reduceMotion,
                    tokens: tokens,
                    height: 6
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
            } else {
                Rectangle()
                    .fill(tokens.isHardware ? tokens.chassisBorder : tokens.hairline)
                    .frame(height: tokens.isHardware ? 1.0 : 0.6)
            }
        }
        .background(tokens.topChromeBackground)
    }

    private func liveHeaderStatusCapsule(tokens: PanelThemeTokens) -> some View {
        let dotColor: Color = {
            switch appState.connectionState {
            case .connected: return tokens.goodAccent
            case .connecting: return tokens.warnAccent
            case .stopped: return tokens.stoppedAccent
            case .disconnected: return tokens.dangerAccent
            }
        }()

        let statusText: String = {
            switch appState.connectionState {
            case .connected:
                let mode = appState.takeoverMode == .tun ? "TUN" : "PROXY"
                let ver = appState.coreVersion == "—" ? "" : " · v\(appState.coreVersion)"
                return "运行中\(ver) · \(mode)"
            case .connecting:
                return "连接中…"
            case .stopped:
                return "已停止"
            case .disconnected:
                return "未连接"
            }
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
                .shadow(color: appState.connectionState.isConnected ? dotColor.opacity(0.65) : .clear, radius: 3)

            Text(statusText)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            tokens.isHardware ? tokens.recessedWell : tokens.segmentWellBackground,
            in: Capsule(style: .continuous)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.isHardware ? tokens.chassisBorder : tokens.cardBorder, lineWidth: 0.75)
        )
    }

    private func settingsTabNavigationRail(tokens: PanelThemeTokens) -> some View {
        let wellRadius: CGFloat = tokens.isLiquid ? 10 : 8
        let wellShape = RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
        let hasUpdates = appState.hasCoreUpdate || appState.hasAppUpdate || appState.pendingRemoteCoreSync != nil

        return HStack(spacing: tokens.isHardware ? 4 : 3) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = draft.selectedTab == tab
                let itemShape = RoundedRectangle(cornerRadius: tokens.isLiquid ? 8 : 6, style: .continuous)

                Button {
                    guard draft.selectedTab != tab else { return }
                    if reduceMotion {
                        draft.selectedTab = tab
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            draft.selectedTab = tab
                        }
                    }
                    if tab == .general {
                        Task { await appState.refreshGroupsSnapshotIfNeeded() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if tokens.isHardware {
                            Circle()
                                .fill(isSelected ? tokens.hardwareOrange : tokens.displayUnlitCell)
                                .frame(width: 5, height: 5)
                                .shadow(
                                    color: isSelected ? tokens.hardwareOrange.opacity(tokens.isDark ? 0.85 : 0.55) : .clear,
                                    radius: isSelected ? 3 : 0
                                )
                        }

                        Image(systemName: tab.symbolName)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? tokens.primaryAccent : tokens.secondaryText)

                        Text(tab.title)
                            .font(
                                tokens.isHardware
                                    ? .system(size: 11.5, weight: isSelected ? .bold : .medium, design: .monospaced)
                                    : .system(size: 12, weight: isSelected ? .semibold : .medium)
                            )
                            .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                            .lineLimit(1)

                        if tab == .core && hasUpdates {
                            Circle()
                                .fill(
                                    appState.hasAppUpdate
                                        ? tokens.warnAccent
                                        : (appState.pendingRemoteCoreSync != nil ? tokens.primaryAccent : tokens.downloadAccent)
                                )
                                .frame(width: 5.5, height: 5.5)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        if tokens.isHardware {
                            itemShape
                                .fill(
                                    LinearGradient(
                                        colors: isSelected
                                            ? [tokens.keycapTop, tokens.keycapBottom]
                                            : [tokens.cardBackground.opacity(0.65), tokens.cardBackground.opacity(0.55)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .overlay(
                                    itemShape.strokeBorder(
                                        isSelected ? tokens.chassisBorder : tokens.chassisBorder.opacity(0.45),
                                        lineWidth: isSelected ? 0.9 : 0.5
                                    )
                                )
                                .shadow(
                                    color: Color.black.opacity(isSelected ? (tokens.isDark ? 0.35 : 0.12) : 0.02),
                                    radius: isSelected ? 1.5 : 0.5,
                                    x: 0,
                                    y: isSelected ? 1 : 0.5
                                )
                        } else if isSelected {
                            itemShape
                                .fill(tokens.activeSegmentBackground)
                                .overlay(
                                    itemShape.strokeBorder(
                                        tokens.isLiquid ? tokens.cardSpecularTop : tokens.cardBorder,
                                        lineWidth: tokens.isLiquid ? 0.8 : 0.55
                                    )
                                )
                                .shadow(
                                    color: Color.black.opacity(tokens.isDark ? 0.24 : 0.08),
                                    radius: tokens.isLiquid ? 4 : 2,
                                    x: 0,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "settingsActiveTab", in: tabNamespace)
                        }
                    }
                    .contentShape(itemShape)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(3)
        .background(tokens.segmentWellBackground, in: wellShape)
        .overlay(
            wellShape.strokeBorder(
                tokens.isHardware ? tokens.chassisBorder : tokens.hairline,
                lineWidth: tokens.isHardware ? 0.9 : 0.6
            )
        )
    }

    // MARK: - Tab 1: 外观与面板 (.general)

    private func generalTab(tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top Full-Width Hero Card: 面板风格与外观 + 3-Theme Visual Picker + Live Mini Menu Bar Preview
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("面板风格与外观")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("实时切换主面板与设置中心视觉风格；外观模式仅作用于窗口，菜单栏图标始终自适应系统")
                                .font(.system(size: 11))
                                .foregroundStyle(tokens.secondaryText)
                        }

                        Spacer(minLength: 8)

                        ThemedSegmentedControl(
                            options: AppearanceMode.allCases,
                            selected: appState.appearanceMode,
                            tokens: tokens,
                            height: 26,
                            title: { $0.displayName }
                        ) { mode in
                            appState.updateAppearanceMode(mode)
                        }
                        .frame(width: 214)
                    }

                    // 3-Theme Visual Picker Grid
                    HStack(spacing: 10) {
                        ForEach(PanelTheme.allCases) { theme in
                            themePickerCard(theme: theme, tokens: tokens)
                        }
                    }

                    cardDivider(tokens: tokens)

                    // Live Mini macOS Menu Bar Preview Strip + Toggle
                    HStack(alignment: .center, spacing: 12) {
                        miniMenuBarPreviewStrip(tokens: tokens)

                        Spacer(minLength: 8)

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("在菜单栏显示实时网速")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(tokens.primaryText)
                            Text("固定宽度双列 ↑/↓（3 秒滑动平均，无跳动）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                        }

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { appState.showMenuBarSpeed },
                                set: { appState.updateShowMenuBarSpeed($0) }
                            )
                        )
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }
            }

            // Bottom 2-Column Bento: Left (~54%) LaunchDaemon Control Bay | Right (~46%) Outbound Groups Orchestrator
            HStack(alignment: .top, spacing: 11) {
                daemonControlBayCard(tokens: tokens)
                    .frame(maxWidth: .infinity)

                outboundGroupsOrchestratorCard(tokens: tokens)
                    .frame(width: 318)
            }
        }
    }

    private func themePickerCard(theme: PanelTheme, tokens: PanelThemeTokens) -> some View {
        let isSelected = appState.panelTheme == theme
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let accent = isSelected ? tokens.primaryAccent : tokens.cardBorder

        return Button {
            appState.updatePanelTheme(theme)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                themeMiniPreviewGraphic(for: theme)
                    .frame(height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                    )

                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(theme.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)
                        Text(theme.shortSubtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tokens.primaryAccent)
                    } else {
                        Circle()
                            .strokeBorder(tokens.cardBorder, lineWidth: 1.2)
                            .frame(width: 14, height: 14)
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? tokens.primaryAccent.opacity(tokens.isDark ? 0.12 : 0.08)
                    : tokens.segmentWellBackground.opacity(0.75),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    accent,
                    lineWidth: isSelected ? 1.5 : 0.7
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func themeMiniPreviewGraphic(for theme: PanelTheme) -> some View {
        switch theme {
        case .classic:
            ZStack(alignment: .topLeading) {
                Color(hex: 0x111928)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Circle().fill(Color(hex: 0x2DD4BF)).frame(width: 5, height: 5)
                        RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0xF1F5F9).opacity(0.85)).frame(width: 44, height: 4)
                        Spacer()
                        Capsule().fill(Color(hex: 0x2DD4BF)).frame(width: 16, height: 8)
                    }
                    Rectangle().fill(Color(hex: 0x94B8E8, opacity: 0.18)).frame(height: 0.5)
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x253653)).frame(height: 11)
                        RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x182338)).frame(height: 11)
                        RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x182338)).frame(height: 11)
                    }
                    // Teal + Indigo mini sparkline bars
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach([0.35, 0.52, 0.45, 0.78, 0.65, 0.92, 0.72, 0.84], id: \.self) { h in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: 0x2DD4BF), Color(hex: 0x818CF8).opacity(0.65)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(maxWidth: .infinity)
                                .frame(height: CGFloat(h * 18.0))
                        }
                    }
                }
                .padding(8)
            }

        case .liquidKinetic:
            ZStack(alignment: .topLeading) {
                Color(hex: 0x0E1422)
                RadialGradient(
                    colors: [Color(hex: 0x22D3EE, opacity: 0.34), Color.clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 80
                )
                RadialGradient(
                    colors: [Color(hex: 0xA78BFA, opacity: 0.28), Color.clear],
                    center: .topTrailing,
                    startRadius: 2,
                    endRadius: 75
                )
                VStack(spacing: 5) {
                    HStack {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.white.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
                            )
                            .frame(height: 22)
                            .overlay(
                                HStack(spacing: 4) {
                                    Circle().fill(Color(hex: 0x22D3EE)).frame(width: 5, height: 5)
                                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.85)).frame(width: 46, height: 4)
                                    Spacer()
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color(hex: 0x22D3EE, opacity: 0.35))
                                        .frame(width: 13, height: 13)
                                }
                                .padding(.horizontal, 6)
                            )
                    }
                    // Cyan -> Violet optical fiber ribbon
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0x22D3EE), Color(hex: 0xA78BFA)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 4.5)
                        .shadow(color: Color(hex: 0x22D3EE, opacity: 0.65), radius: 3)

                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.white.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.white.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                    }
                    .frame(height: 18)
                }
                .padding(8)
            }

        case .tactileHardware:
            let darkPreview = tokens.isDark
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: darkPreview
                        ? [Color(hex: 0x1F2126), Color(hex: 0x17181C)]
                        : [Color(hex: 0xF6F4EE), Color(hex: 0xECE9E1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(darkPreview ? Color(hex: 0xEEF2F6, opacity: 0.75) : Color(hex: 0x181A1F, opacity: 0.75))
                            .frame(width: 42, height: 4)
                        Spacer()
                        // Signal Orange pill
                        RoundedRectangle(cornerRadius: 3)
                            .fill(darkPreview ? Color(hex: 0xFF6B2B) : Color(hex: 0xEA580C))
                            .frame(width: 20, height: 9)
                    }
                    // Recessed Silver-Sage LCD (Light) or Obsidian OLED (Dark)
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(
                                LinearGradient(
                                    colors: darkPreview
                                        ? [Color(hex: 0x08090B), Color(hex: 0x08090B)]
                                        : [Color(hex: 0xDDE0D8), Color(hex: 0xE4E6DF), Color(hex: 0xDADCD4)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(darkPreview ? Color(hex: 0x262930) : Color(hex: 0xBFBBB0), lineWidth: 0.8)
                            )
                        HStack(alignment: .bottom, spacing: 2.5) {
                            ForEach([0.4, 0.7, 0.55, 0.9, 0.65, 0.82, 0.5, 0.75, 0.6, 0.88], id: \.self) { h in
                                RoundedRectangle(cornerRadius: 0.8)
                                    .fill(darkPreview ? Color(hex: 0x2DD4BF) : Color(hex: 0x0D9488))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: CGFloat(h * 18.0))
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                    }
                    .frame(height: 33)
                }
                .padding(8)
            }
        }
    }

    private func miniMenuBarPreviewStrip(tokens: PanelThemeTokens) -> some View {
        let barShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "apple.logo")
                    .font(.system(size: 10, weight: .semibold))
                Text("Finder")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(tokens.secondaryText)

            Spacer(minLength: 14)

            HStack(spacing: 5) {
                Image(systemName: "hexagon.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tokens.primaryAccent)
                if appState.showMenuBarSpeed {
                    Text("↓ 4.8 M/s · ↑ 620 K/s")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(tokens.primaryText)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tokens.activeSegmentBackground, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(tokens.cardBorder, lineWidth: 0.6)
            )
        }
        .padding(.horizontal, 10)
        .frame(width: 286, height: 28)
        .background(tokens.recessedWell, in: barShape)
        .overlay(barShape.strokeBorder(tokens.isHardware ? tokens.chassisBorder : tokens.hairline, lineWidth: 0.7))
    }

    private func daemonControlBayCard(tokens: PanelThemeTokens) -> some View {
        ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text("LaunchDaemon 守护与自启")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    daemonStatusBadge(tokens: tokens)
                    Spacer(minLength: 4)
                    Button("刷新状态") {
                        Task { await appState.refreshHelperStatus() }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 22))
                    .font(.system(size: 10.5, weight: .medium))
                    .focusEffectDisabled()
                }

                // Helper version / socket / PID readout well (uses recessed LCD/OLED in Hardware)
                instrumentReadoutWell(tokens: tokens) {
                    if appState.helperInstalled, let status = appState.helperStatus {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("HELPER v\(status.helperVersion)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText)
                                Spacer()
                                Text(status.pid.map { "PID \($0)" } ?? "CORE STOPPED")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(status.pid != nil ? tokens.goodAccent : tokens.secondaryText)
                            }
                            Text("Socket: \(appState.helperClient.socketPath)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(appState.helperClient.socketPath)
                        }
                    } else {
                        Text("未检测到本机守护服务 Socket。支持一键初始化或手动运行安装脚本（0600 权限 + UID 校验，无免密 sudoers）。")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText)
                    }
                }

                if appState.helperInstalled {
                    HStack(spacing: 7) {
                        Button("启动") {
                            Task { await appState.startCoreService() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 24))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isCoreEffectivelyRunning || appState.isDaemonBusy)
                        .opacity((appState.isCoreEffectivelyRunning || appState.isDaemonBusy) ? 0.45 : 1.0)

                        Button("停止") {
                            Task { await appState.stopCoreService() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, height: 24))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(!appState.isCoreEffectivelyRunning || appState.isDaemonBusy)
                        .opacity((!appState.isCoreEffectivelyRunning || appState.isDaemonBusy) ? 0.45 : 1.0)

                        Button("重启") {
                            Task { await appState.restartCoreService() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                        .font(.system(size: 11, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(appState.isDaemonBusy)

                        Spacer()

                        if appState.isDaemonBusy {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.72)
                                    .frame(width: 12, height: 12)
                                Text("执行中…")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await appState.runOneClickSetupWizard() }
                            } label: {
                                HStack(spacing: 5) {
                                    if appState.isRunningSetupWizard {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.72)
                                            .frame(width: 12, height: 12)
                                    }
                                    Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                                }
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    height: 24
                                )
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                            HStack(spacing: 6) {
                                Text(installDaemonCommand)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(tokens.secondaryText)
                                    .lineLimit(1)
                                Button {
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(installDaemonCommand, forType: .string)
                                    draft.copiedInstallCommand = true
                                } label: {
                                    Image(systemName: draft.copiedInstallCommand ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(draft.copiedInstallCommand ? tokens.goodAccent : tokens.secondaryText)
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                                .help("复制安装命令")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                if appState.helperNeedsUpgrade, let outdated = appState.outdatedHelperVersionLabel {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.warnAccent)
                        Text("守护服务 v\(outdated) 过旧，升级后才能自动安装应用更新。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button {
                            Task { await appState.upgradeHelperIfNeeded() }
                        } label: {
                            HStack(spacing: 4) {
                                if appState.isUpgradingHelper {
                                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11)
                                }
                                Text(appState.isUpgradingHelper ? "升级中…" : "升级守护服务")
                            }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .hardwareOrange, height: 22))
                        .font(.system(size: 10.5, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isUpgradingHelper || appState.isDaemonBusy || appState.isRunningSetupWizard)
                    }
                    .padding(8)
                    .background(tokens.warnAccent.opacity(tokens.isDark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else if let helperFeedback = appState.helperUpgradeFeedback {
                    inlineFeedbackRow(success: true, text: helperFeedback, tokens: tokens)
                } else if let helperErr = appState.helperUpgradeError {
                    inlineFeedbackRow(success: false, text: helperErr, tokens: tokens)
                }

                if !appState.externalConflictPIDs.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.warnAccent)
                            .padding(.top, 1)
                        Text("检测到外部 sing-box 进程（PID \(appState.externalConflictPIDs.map(String.init).joined(separator: ", "))），切到独立守护前需先退出 GUI.for.SingBox。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.warnAccent)
                    }
                }

                cardDivider(tokens: tokens)

                settingsToggleRow(
                    title: "登录 macOS 时自动启动 SingBoxMenuBar",
                    subtitle: appState.loginItemStatusMessage,
                    isOn: Binding(
                        get: { appState.loginItemEnabled },
                        set: { appState.setLoginItemEnabled($0) }
                    ),
                    tokens: tokens
                )

                if appState.helperInstalled {
                    cardDivider(tokens: tokens)
                    settingsToggleRow(
                        title: "LaunchDaemon 开机自启偏好",
                        subtitle: "由系统 plist RunAtLoad 控制，记录此机期望开机行为",
                        isOn: Binding(
                            get: { appState.phase2DaemonAutostart },
                            set: { appState.updatePhase2DaemonAutostart($0) }
                        ),
                        tokens: tokens
                    )
                }
            }
        }
    }

    private func outboundGroupsOrchestratorCard(tokens: PanelThemeTokens) -> some View {
        let allGroups = appState.manageableGroups

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 6) {
                    Text("策略组编排器")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Button("智能排序") {
                        appState.resetGroupOrderToSmartDefault()
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.groupOrder.isEmpty)
                    .opacity(appState.groupOrder.isEmpty ? 0.45 : 1.0)
                    .help("恢复智能默认排序")

                    Button("全部显示") {
                        appState.showAllGroups()
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.hiddenGroupTags.isEmpty)
                    .opacity(appState.hiddenGroupTags.isEmpty ? 0.45 : 1.0)
                }

                if allGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.stack.3d.up.slash")
                                .font(.system(size: 13))
                                .foregroundStyle(tokens.tertiaryText)
                            Text(appState.connectionState.isConnected ? "尚未加载节点组列表" : "未连接到 sing-box API")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.primaryText)
                        }
                        Text("连接后可在此拖拽或点击上下箭头调整顺序，并控制各节点组是否在主面板显示。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                        Button("立即加载") {
                            Task { await appState.refreshGroupsSnapshotIfNeeded(force: true) }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 22))
                        .font(.system(size: 10.5, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(!appState.connectionState.isConnected)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(allGroups.enumerated()), id: \.element.id) { index, group in
                            groupManagementRow(group: group, index: index, totalCount: allGroups.count, tokens: tokens)
                            if index < allGroups.count - 1 {
                                cardDivider(tokens: tokens)
                            }
                        }
                    }
                    .background(tokens.segmentWellBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(tokens.hairline, lineWidth: 0.6)
                    )
                }
            }
        }
    }

    private func groupManagementRow(
        group: ProxyGroup,
        index: Int,
        totalCount: Int,
        tokens: PanelThemeTokens
    ) -> some View {
        let isHidden = appState.isGroupHidden(group.tag)
        let isDropTarget = draft.dropTargetGroupTag == group.tag

        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tokens.tertiaryText)
                .frame(width: 12)

            Text(group.tag)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isHidden ? tokens.secondaryText : tokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            groupCategoryBadge(group.categoryBadgeTitle, dimmed: isHidden, tokens: tokens)

            Spacer(minLength: 4)

            HStack(spacing: 1) {
                Button {
                    appState.moveGroup(at: index, direction: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(index == 0 ? tokens.tertiaryText : tokens.secondaryText)
                        .frame(width: 19, height: 19)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(index == 0)
                .help("上移")

                Button {
                    appState.moveGroup(at: index, direction: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(index >= totalCount - 1 ? tokens.tertiaryText : tokens.secondaryText)
                        .frame(width: 19, height: 19)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            .controlSize(.mini)
            .help(isHidden ? "在主面板中显示此节点组" : "在主面板中隐藏此节点组")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(isDropTarget ? tokens.primaryAccent.opacity(0.14) : Color.clear)
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(tokens.primaryAccent)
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

    private func groupCategoryBadge(_ title: String, dimmed: Bool, tokens: PanelThemeTokens) -> some View {
        let tint: Color
        switch title {
        case "手选": tint = tokens.primaryAccent
        case "自动": tint = tokens.downloadAccent
        default: tint = tokens.secondaryText
        }
        return Text(title)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(dimmed ? 0.08 : (tokens.isDark ? 0.20 : 0.14)), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .foregroundStyle(dimmed ? tokens.secondaryText : tint)
            .fixedSize()
    }

    // MARK: - Tab 2: 连接与安全 (.connection)

    private func connectionTab(tokens: PanelThemeTokens) -> some View {
        let isValidLoopback = LoopbackURLValidator.isLoopback(draft.draftAPIURL)
        let trimmedDraftURL = draft.draftAPIURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDirtyURL = trimmedDraftURL != appState.apiBaseURLString
        let dashboardTarget = LoopbackURLValidator.dashboardURL(from: draft.draftAPIURL)

        return VStack(alignment: .leading, spacing: 12) {
            // Top Full-Width Loopback Connection Health Hero
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill((isValidLoopback ? tokens.goodAccent : tokens.dangerAccent).opacity(tokens.isDark ? 0.18 : 0.12))
                                .frame(width: 36, height: 36)
                            Image(systemName: isValidLoopback ? "checkmark.shield.fill" : "xmark.shield.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isValidLoopback ? tokens.goodAccent : tokens.dangerAccent)
                        }

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 6) {
                                Text("本机回环连接健康度")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(tokens.primaryText)
                                Text(appState.endpointHostPortDisplay)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                            Text(
                                isValidLoopback
                                    ? "安全回环策略已启用：仅允许连接 127.0.0.1 / localhost / ::1 原生 gRPC-Web API"
                                    : "安全拦截：当前输入的 API 地址非本机回环，已拒绝连接"
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(isValidLoopback ? tokens.secondaryText : tokens.dangerAccent)
                        }

                        Spacer(minLength: 8)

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
                            HStack(spacing: 5) {
                                if draft.isTestingConnection {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.72)
                                        .frame(width: 11, height: 11)
                                }
                                Text(draft.isTestingConnection ? "测试中…" : "测试连接")
                            }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 26))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(!isValidLoopback || draft.isTestingConnection)

                        if let dashboardTarget {
                            Button("Dashboard ↗") {
                                NSWorkspace.shared.open(dashboardTarget)
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 26))
                            .font(.system(size: 11, weight: .medium))
                            .focusEffectDisabled()
                            .help("在默认浏览器中打开 \(dashboardTarget.absoluteString)")
                        }
                    }

                    if let status = draft.connectionTestStatus {
                        inlineFeedbackRow(success: status.success, text: status.message, tokens: tokens)
                    }
                }
            }

            // Middle 2-Column Bento: Left gRPC-Web Endpoint | Right Keychain Vault
            HStack(alignment: .top, spacing: 11) {
                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("gRPC-Web 回环端点")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        Text("sing-box 1.14 原生控制接口（仅允许本机回环地址）")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)

                        TextField("http://127.0.0.1:20124", text: $draft.draftAPIURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .onChange(of: draft.draftAPIURL) { _, _ in
                                draft.connectionTestStatus = nil
                                draft.apiSaveFeedback = nil
                            }

                        HStack(spacing: 6) {
                            Image(systemName: isValidLoopback ? "checkmark.shield.fill" : "xmark.shield.fill")
                                .foregroundStyle(isValidLoopback ? tokens.goodAccent : tokens.dangerAccent)
                                .font(.system(size: 10.5))
                            Text(isValidLoopback ? "已通过回环校验" : "仅允许 127.0.0.1 / localhost / ::1")
                                .font(.system(size: 10.5))
                                .foregroundStyle(isValidLoopback ? tokens.secondaryText : tokens.dangerAccent)
                            Spacer()
                        }

                        HStack(spacing: 8) {
                            Button("恢复默认") {
                                draft.draftAPIURL = AppSettings.defaultAPIBaseURL
                                draft.connectionTestStatus = nil
                                draft.apiSaveFeedback = nil
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                            .font(.system(size: 11, weight: .medium))
                            .focusEffectDisabled()
                            .disabled(trimmedDraftURL == AppSettings.defaultAPIBaseURL)
                            .opacity(trimmedDraftURL == AppSettings.defaultAPIBaseURL ? 0.45 : 1.0)

                            Button("保存并重连") {
                                appState.updateAPIBaseURL(draft.draftAPIURL)
                                appState.reconnect()
                                draft.apiSaveFeedback = "已保存并触发重连"
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    height: 24
                                )
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(!isValidLoopback || (!isDirtyURL && appState.connectionState.isConnected))
                            .opacity((!isValidLoopback || (!isDirtyURL && appState.connectionState.isConnected)) ? 0.45 : 1.0)

                            Spacer()
                        }

                        if let apiFeedback = draft.apiSaveFeedback {
                            inlineFeedbackRow(success: true, text: apiFeedback, tokens: tokens)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 7) {
                            Text("macOS Keychain 密钥保险箱")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            keychainStatusBadge(stored: appState.hasStoredAPISecret, tokens: tokens)
                            Spacer()
                        }

                        Text("Keychain: \(KeychainStore.defaultService)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(tokens.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        SecureField("输入新的 Bearer 密钥（加密存入，永不回显明文）", text: $draft.draftSecret)
                            .textFieldStyle(.roundedBorder)

                        HStack(spacing: 8) {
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
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 24))
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(draft.draftSecret.isEmpty)
                            .opacity(draft.draftSecret.isEmpty ? 0.45 : 1.0)

                            Button("清除", role: .destructive) {
                                draft.showClearSecretConfirmation = true
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, height: 24))
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(!appState.hasStoredAPISecret)
                            .opacity(!appState.hasStoredAPISecret ? 0.45 : 1.0)

                            Spacer()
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
                            inlineFeedbackRow(success: true, text: secretFeedback, tokens: tokens)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // Bottom Full-Width Terminal Card: Proxy Env Template
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("终端代理环境变量模板（Proxy Env）")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Spacer()
                        Text("点击主面板或右键菜单中的 Proxy Env 将复制此命令")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                    }

                    TextField("export https_proxy=...", text: $draft.draftProxyEnv, axis: .vertical)
                        .lineLimit(2...3)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onChange(of: draft.draftProxyEnv) { _, _ in
                            draft.proxyEnvFeedback = nil
                        }

                    HStack(spacing: 8) {
                        if let proxyFeedback = draft.proxyEnvFeedback {
                            inlineFeedbackRow(success: true, text: proxyFeedback, tokens: tokens)
                        }
                        Spacer()

                        Button("复制测试") {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(draft.draftProxyEnv, forType: .string)
                            draft.proxyEnvFeedback = "已复制到剪贴板"
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                        .font(.system(size: 11, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(draft.draftProxyEnv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("恢复默认") {
                            draft.draftProxyEnv = AppSettings.defaultProxyEnvTemplate
                            draft.proxyEnvFeedback = nil
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                        .font(.system(size: 11, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(draft.draftProxyEnv == AppSettings.defaultProxyEnvTemplate)
                        .opacity(draft.draftProxyEnv == AppSettings.defaultProxyEnvTemplate ? 0.45 : 1.0)

                        Button("保存模板") {
                            appState.updateProxyEnvTemplate(draft.draftProxyEnv)
                            draft.proxyEnvFeedback = "模板已保存"
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 24))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(draft.draftProxyEnv == appState.proxyEnvTemplate)
                        .opacity(draft.draftProxyEnv == appState.proxyEnvTemplate ? 0.45 : 1.0)
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 核心与同步 (.core)

    private func coreAndUpdatesTab(tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if appState.needsEnvironmentSetup {
                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 7) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tokens.primaryAccent)
                            Text("一键初始化本机托管环境")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                        }
                        Text("检测到本机尚未初始化 sing-box 托管环境（未安装 LaunchDaemon 或缺少托管核心）。选择一份现有 config.json 即可自动生成独立 0600 配置、写入 Keychain 密钥并安装守护服务。")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.secondaryText)

                        HStack(spacing: 10) {
                            Button {
                                Task { await appState.runOneClickSetupWizard() }
                            } label: {
                                HStack(spacing: 5) {
                                    if appState.isRunningSetupWizard {
                                        ProgressView().controlSize(.mini).scaleEffect(0.72).frame(width: 12, height: 12)
                                    }
                                    Text(appState.isRunningSetupWizard ? "正在初始化…" : "一键安装并开启 TUN…")
                                }
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    height: 24
                                )
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)

                            if let fb = appState.setupWizardFeedback {
                                inlineFeedbackRow(success: true, text: fb, tokens: tokens)
                            } else if let err = appState.setupWizardError {
                                inlineFeedbackRow(success: false, text: err, tokens: tokens)
                            }
                        }
                    }
                }
            }

            // Row 1 of 2×2 Mission Control Bento Grid
            HStack(alignment: .top, spacing: 11) {
                coreSafeUpdateCard(tokens: tokens)
                    .frame(maxWidth: .infinity)

                appSelfUpdateCard(tokens: tokens)
                    .frame(maxWidth: .infinity)
            }

            // Row 2: Full-Width Multi-Device Cloud Sync Bento Card (iCloud Drive / WebDAV)
            cloudSyncCard(tokens: tokens)

            // Row 3: Full-Width Rule-Set Inspector Card
            ruleSetInspectorCard(tokens: tokens)
        }
    }

    private func coreSafeUpdateCard(tokens: PanelThemeTokens) -> some View {
        let stepTitles = ["1.SHA256", "2.备份旧核", "3.check", "4.原子重启"]
        let completedSteps = appState.coreUpdateSteps.count

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("sing-box 核心安全更新")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    Button {
                        Task { await appState.checkCoreUpdate(force: true) }
                    } label: {
                        Text(appState.isCheckingUpdates ? "检查中…" : "立即检查")
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.isCheckingUpdates)

                    Button("Release Notes ↗") {
                        appState.openLatestReleaseNotes()
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                }

                instrumentReadoutWell(tokens: tokens) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("当前运行：v\(appState.coreVersion)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText)
                            Spacer()
                        }
                        if let latest = appState.latestRelease {
                            Text("最新稳定版：\(latest.tagName)" + (appState.hasCoreUpdate ? "（可更新）" : "（已是最新）"))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(appState.hasCoreUpdate ? tokens.primaryAccent : (tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText))
                        } else {
                            Text("最新稳定版：尚未检查")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText)
                        }
                    }
                }

                // 4-Step Safe Transaction Visual Stepper
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(Array(stepTitles.enumerated()), id: \.offset) { idx, title in
                            let lit = idx < completedSteps
                            Text(title)
                                .font(.system(size: 9.5, weight: lit ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(lit ? tokens.goodAccent : tokens.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    lit
                                        ? tokens.goodAccent.opacity(tokens.isDark ? 0.18 : 0.12)
                                        : tokens.segmentWellBackground,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(lit ? tokens.goodAccent.opacity(0.45) : tokens.hairline, lineWidth: 0.6)
                                )
                        }
                    }

                    if !appState.coreUpdateSteps.isEmpty {
                        Button(draft.showCoreStepsDetail ? "收起执行日志" : "查看执行步骤（\(completedSteps) 条）") {
                            draft.showCoreStepsDetail.toggle()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.primaryAccent)

                        if draft.showCoreStepsDetail {
                            VStack(alignment: .leading, spacing: 2.5) {
                                ForEach(Array(appState.coreUpdateSteps.enumerated()), id: \.offset) { idx, step in
                                    Text("\(idx + 1). \(step)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(tokens.secondaryText)
                                }
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                // Update & Rollback Buttons
                HStack(spacing: 7) {
                    Button {
                        Task { await appState.performCoreUpdate(targetVersion: appState.latestRelease?.tagName) }
                    } label: {
                        HStack(spacing: 4) {
                            if appState.isDaemonBusy {
                                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11)
                            }
                            Text(
                                appState.hasCoreUpdate
                                    ? "一键更新至 \(appState.latestRelease?.tagName ?? "最新版")"
                                    : "重装最新稳定版"
                            )
                        }
                    }
                    .buttonStyle(
                        ThemedPillButtonStyle(
                            tokens: tokens,
                            variant: appState.hasCoreUpdate
                                ? (tokens.isHardware ? .hardwareOrange : .prominent)
                                : .standard,
                            height: 24
                        )
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .focusEffectDisabled()
                    .disabled(!appState.helperInstalled || appState.isDaemonBusy)
                    .opacity((!appState.helperInstalled || appState.isDaemonBusy) ? 0.45 : 1.0)

                    Button {
                        Task { await appState.performCoreRollback() }
                    } label: {
                        Text(appState.helperStatus?.backupVersion.map { "回滚 (v\($0))" } ?? "回滚旧版")
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                    .font(.system(size: 10.5, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(!appState.helperInstalled || appState.helperStatus?.backupVersion == nil || appState.isDaemonBusy)
                    .opacity((!appState.helperInstalled || appState.helperStatus?.backupVersion == nil || appState.isDaemonBusy) ? 0.45 : 1.0)

                    Spacer(minLength: 0)
                }

                cardDivider(tokens: tokens)

                HStack(spacing: 8) {
                    Text("检查频率")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)
                    Spacer()
                    ThemedSegmentedControl(
                        options: UpdateCheckFrequency.allCases,
                        selected: appState.updateCheckFrequency,
                        tokens: tokens,
                        height: 24,
                        title: { $0.displayName }
                    ) { freq in
                        appState.updateCheckFrequency(freq)
                    }
                    .frame(width: 210)
                }

                settingsToggleRow(
                    title: "菜单栏图标显示更新蓝点",
                    subtitle: nil,
                    isOn: Binding(
                        get: { appState.showUpdateBadge },
                        set: { appState.updateShowUpdateBadge($0) }
                    ),
                    tokens: tokens
                )

                settingsToggleRow(
                    title: "自动升级核心",
                    subtitle: "检测到新核心后在空闲时自动校验替换，失败自动回滚",
                    isOn: Binding(
                        get: { appState.coreAutoUpdateEnabled },
                        set: { appState.updateCoreAutoUpdateEnabled($0) }
                    ),
                    tokens: tokens
                )

                if appState.coreAutoUpdateEnabled && !appState.helperInstalled {
                    inlineNoticeRow(
                        symbol: "exclamationmark.circle.fill",
                        tint: tokens.warnAccent,
                        text: "需先安装本机守护服务后才可自动升级核心，目前仅保留更新提醒",
                        tokens: tokens
                    )
                }

                if let pendingCore = appState.pendingAutoCoreUpdateVersion {
                    inlineNoticeRow(
                        symbol: "clock.arrow.circlepath",
                        tint: tokens.primaryAccent,
                        text: "\(Self.displayVersionTag(pendingCore)) 已就绪，关闭窗口空闲后将自动升级",
                        tokens: tokens
                    )
                }

                if let failedCore = appState.coreAutoUpdateFailedVersion {
                    inlineNoticeRow(
                        symbol: "exclamationmark.triangle.fill",
                        tint: tokens.warnAccent,
                        text: "\(Self.displayVersionTag(failedCore)) 上次自动升级未完成，可手动点击一键更新",
                        tokens: tokens
                    )
                }

                if let err = appState.updateCheckError {
                    inlineFeedbackRow(success: false, text: err, tokens: tokens)
                } else if appState.isDaemonBusy, let label = appState.daemonOperationLabel {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).scaleEffect(0.72).frame(width: 11, height: 11)
                        Text(label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                    }
                } else if let feedback = appState.daemonFeedbackMessage {
                    inlineFeedbackRow(success: true, text: feedback, tokens: tokens)
                } else if let daemonErr = appState.daemonErrorMessage {
                    inlineFeedbackRow(success: false, text: daemonErr, tokens: tokens)
                }
            }
        }
    }

    private func appSelfUpdateCard(tokens: PanelThemeTokens) -> some View {
        let releaseNotesURL = appState.latestAppUpdate?.htmlURL
            ?? URL(string: "https://github.com/pharder56k/sing-box-menubar-app/releases")!
        let formattedNotes: FormattedReleaseNotes? = {
            guard appState.hasAppUpdate, let latest = appState.latestAppUpdate else { return nil }
            let parsed = ReleaseNotesFormatter.parse(latest.notes, maxItems: 4)
            return parsed.items.isEmpty ? nil : parsed
        }()

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                // Header: Icon + Title + Compact Dual Actions
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tokens.primaryAccent)
                    Text("应用自更新")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Button {
                        Task { await appState.checkAppUpdate(force: true) }
                    } label: {
                        HStack(spacing: 4) {
                            if appState.appUpdateCheckState == .checking {
                                ProgressView().controlSize(.mini).scaleEffect(0.68).frame(width: 10, height: 10)
                            }
                            Text(appState.appUpdateCheckState == .checking ? "检查中…" : "检查更新")
                        }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.appUpdateCheckState == .checking)

                    Button("更新日志 ↗") {
                        NSWorkspace.shared.open(releaseNotesURL)
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                }

                // Single-Line Version Status Capsule
                appVersionStatusCapsule(tokens: tokens)

                // Structured Highlights (shown ONLY when a newer version is available)
                if let formattedNotes, let latest = appState.latestAppUpdate {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("新版本亮点")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tokens.secondaryText)

                        VStack(alignment: .leading, spacing: 5.5) {
                            ForEach(Array(formattedNotes.items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    releaseNoteKindBadge(item.kind, tokens: tokens)
                                    Self.markdownInlineText(item.text)
                                        .font(.system(size: 11))
                                        .foregroundStyle(tokens.primaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }

                        if formattedNotes.hasMore {
                            Button("在 GitHub 查看完整变更日志 ↗") {
                                NSWorkspace.shared.open(latest.htmlURL)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tokens.primaryAccent)
                            .padding(.top, 1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tokens.segmentWellBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(tokens.hairline, lineWidth: 0.6)
                    )
                }

                cardDivider(tokens: tokens)

                settingsToggleRow(
                    title: "自动检查应用更新",
                    subtitle: "启动后延迟约 5 秒静默检查，此后按核心更新频率节流",
                    isOn: Binding(
                        get: { appState.appAutoCheckEnabled },
                        set: { appState.updateAppAutoCheckEnabled($0) }
                    ),
                    tokens: tokens
                )

                settingsToggleRow(
                    title: "自动下载并静默升级应用",
                    subtitle: "窗口关闭空闲后自动免密码替换并重启（需已安装守护服务）",
                    isOn: Binding(
                        get: { appState.appAutoInstallEnabled },
                        set: { appState.updateAppAutoInstallEnabled($0) }
                    ),
                    tokens: tokens
                )

                if appState.appAutoInstallEnabled
                    && !(appState.helperInstalled
                        && AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: appState.helperStatus?.helperVersion)) {
                    inlineNoticeRow(
                        symbol: "exclamationmark.circle.fill",
                        tint: tokens.warnAccent,
                        text: "需先安装或升级守护服务（≥ v0.4.0）后才可免密码自动替换，目前仅保留更新角标提醒",
                        tokens: tokens
                    )
                }

                if let pendingApp = appState.pendingAutoAppInstallVersion {
                    inlineNoticeRow(
                        symbol: "clock.arrow.circlepath",
                        tint: tokens.primaryAccent,
                        text: "\(Self.displayVersionTag(pendingApp)) 已就绪，关闭窗口空闲后将自动升级",
                        tokens: tokens
                    )
                }

                if let failedApp = appState.appAutoInstallFailedVersion {
                    inlineNoticeRow(
                        symbol: "exclamationmark.triangle.fill",
                        tint: tokens.warnAccent,
                        text: "\(Self.displayVersionTag(failedApp)) 上次自动升级未完成，可手动点击立即更新",
                        tokens: tokens
                    )
                }

                if appState.isAppUpdating, let progress = appState.appUpdateProgressText {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).scaleEffect(0.72).frame(width: 11, height: 11)
                        Text(progress)
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                    }
                } else if let feedback = appState.appUpdateFeedback {
                    inlineFeedbackRow(success: true, text: feedback, tokens: tokens)
                } else if let err = appState.appUpdateError {
                    inlineFeedbackRow(success: false, text: err, tokens: tokens)
                }
            }
        }
    }

    private func appVersionStatusCapsule(tokens: PanelThemeTokens) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let accent = tokens.isHardware ? tokens.hardwareOrange : tokens.primaryAccent
        let primaryLabelColor = tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText
        let mutedLabelColor = tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText

        return HStack(alignment: .center, spacing: 7) {
            if appState.hasAppUpdate, let latest = appState.latestAppUpdate {
                Circle()
                    .fill(accent)
                    .frame(width: 6.5, height: 6.5)

                Text("v\(appState.currentAppVersion) → \(Self.displayVersionTag(latest.version))")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(primaryLabelColor)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Button {
                    Task { await appState.performAppUpdate() }
                } label: {
                    HStack(spacing: 4) {
                        if appState.isAppUpdating {
                            ProgressView().controlSize(.mini).scaleEffect(0.68).frame(width: 10, height: 10)
                        }
                        Text(appUpdateButtonTitle)
                    }
                }
                .buttonStyle(
                    ThemedPillButtonStyle(
                        tokens: tokens,
                        variant: tokens.isHardware ? .hardwareOrange : .prominent,
                        horizontalPadding: 9,
                        height: 22
                    )
                )
                .font(.system(size: 10.5, weight: .semibold))
                .fixedSize(horizontal: true, vertical: false)
                .focusEffectDisabled()
                .disabled(appState.isAppUpdating)
            } else {
                Circle()
                    .fill(tokens.goodAccent)
                    .frame(width: 6.5, height: 6.5)

                Text("v\(appState.currentAppVersion)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(primaryLabelColor)
                    .lineLimit(1)

                let pillText: String = {
                    if appState.appUpdateCheckState == .checking { return "检查中" }
                    if appState.latestAppUpdate != nil { return "已是最新" }
                    return "当前版本"
                }()

                Text(pillText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.goodAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(tokens.goodAccent.opacity(tokens.isDark ? 0.18 : 0.13), in: Capsule())

                Spacer(minLength: 6)

                if let published = appState.latestAppUpdate?.publishedAt {
                    Text(published.formatted(date: .abbreviated, time: .omitted))
                        .font(.system(size: 10))
                        .foregroundStyle(mutedLabelColor)
                        .lineLimit(1)
                } else if let lastChecked = appState.lastAppUpdateCheckDate {
                    Text("检查于 \(Self.relativeSyncTime(from: lastChecked))")
                        .font(.system(size: 10))
                        .foregroundStyle(mutedLabelColor)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if tokens.isHardware {
                shape
                    .fill(tokens.displaySurfaceGradient)
                    .overlay(shape.strokeBorder(tokens.displayBorder, lineWidth: 0.9))
            } else {
                shape
                    .fill(tokens.segmentWellBackground)
                    .overlay(shape.strokeBorder(tokens.hairline, lineWidth: 0.6))
            }
        }
    }

    private func releaseNoteKindBadge(_ kind: ReleaseNoteKind, tokens: PanelThemeTokens) -> some View {
        let tint: Color = {
            switch kind {
            case .feature: return tokens.primaryAccent
            case .fix: return tokens.goodAccent
            case .improvement: return tokens.downloadAccent
            }
        }()
        return Text(kind.displayName)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(tokens.isDark ? 0.20 : 0.13), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private static func markdownInlineText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }

    private func ruleSetInspectorCard(tokens: PanelThemeTokens) -> some View {
        let isDirtyPath = draft.draftConfigPath.trimmingCharacters(in: .whitespacesAndNewlines) != appState.effectiveDisplayConfigPath

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Rule-Set 规则集与 cache.db")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    if !appState.helperInstalled {
                        Text("只读")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tokens.secondaryText)
                    }
                }

                HStack(spacing: 5) {
                    TextField("config.json 路径", text: $draft.draftConfigPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5, design: .monospaced))
                        .onSubmit { commitDraftConfigPath() }

                    if isDirtyPath {
                        Button("应用") { commitDraftConfigPath() }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 7, height: 22))
                            .font(.system(size: 10, weight: .semibold))
                            .focusEffectDisabled()
                    }

                    Button("选择…") { chooseConfigFile() }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 22))
                        .font(.system(size: 10, weight: .medium))
                        .focusEffectDisabled()

                    Button("刷新") {
                        commitDraftConfigPath()
                        Task { await appState.refreshRuleSetInspection() }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 22))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                }

                if let report = appState.ruleSetReport {
                    HStack(spacing: 6) {
                        statTile(title: "远程 .srs", value: "\(report.remoteCount)", tokens: tokens)
                        statTile(title: "本地规则", value: "\(report.localCount)", tokens: tokens)
                        statTile(
                            title: "cache.db",
                            value: report.cacheFile.exists
                                ? (report.cacheFile.fileSizeBytes.map { SpeedSmoother.formatByteCount($0) } ?? "存在")
                                : (report.cacheFile.enabled ? "未生成" : "未启用"),
                            tokens: tokens
                        )
                        .help("cache.db 路径：\(report.cacheFile.resolvedPath)")
                    }

                    if report.entries.isEmpty {
                        Text("配置中未定义 route.rule_set 条目。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.secondaryText)
                    } else {
                        let displayedEntries = draft.showAllRuleSets
                            ? report.entries
                            : Array(report.entries.prefix(12))

                        VStack(spacing: 0) {
                            ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { idx, entry in
                                HStack(spacing: 6) {
                                    Text(entry.tag)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(tokens.primaryText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    Text(entry.type)
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(
                                            (entry.isRemote ? tokens.downloadAccent : tokens.secondaryText).opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        )
                                        .foregroundStyle(entry.isRemote ? tokens.downloadAccent : tokens.secondaryText)
                                    Text(entry.updateInterval.map { "\($0)" } ?? entry.format)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(tokens.secondaryText)
                                        .frame(width: 46, alignment: .trailing)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .help(entry.sourceDisplay ?? entry.tag)

                                if idx < displayedEntries.count - 1 {
                                    cardDivider(tokens: tokens)
                                }
                            }
                        }
                        .background(tokens.segmentWellBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))

                        if report.entries.count > 12 {
                            HStack {
                                Text("共 \(report.entries.count) 条规则集")
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                Button(draft.showAllRuleSets ? "收起至前 12 条" : "展开全部 \(report.entries.count) 条") {
                                    draft.showAllRuleSets.toggle()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(tokens.primaryAccent)
                            }
                        }
                    }
                } else if let err = appState.ruleSetError {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }

                Button {
                    Task { await appState.performRuleSetRefresh() }
                } label: {
                    Text(appState.isDaemonBusy ? "执行中…" : "立即刷新规则集（带 cache.db 备份）")
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                .font(.system(size: 10.5, weight: .medium))
                .focusEffectDisabled()
                .disabled(!appState.helperInstalled || appState.isDaemonBusy)
                .opacity((!appState.helperInstalled || appState.isDaemonBusy) ? 0.45 : 1.0)
            }
        }
    }

    private func cloudSyncCard(tokens: PanelThemeTokens) -> some View {
        let isEnabled = appState.syncBackendKind != .disabled
        let badgeColor: Color = {
            switch appState.syncBackendKind {
            case .disabled: return tokens.secondaryText
            case .icloudDrive: return tokens.downloadAccent
            case .webdav: return tokens.primaryAccent
            }
        }()

        let subtitleText: String = {
            let timePart: String
            if let syncedAt = appState.lastSyncedAt, appState.lastSyncedRevision > 0 {
                timePart = "上次同步 \(Self.relativeSyncTime(from: syncedAt))"
            } else {
                timePart = "尚未同步"
            }
            if appState.isFullAutoBidirectionalSyncActive {
                return "全自动双向同步运行中 · \(timePart)"
            }
            return "本机：\(appState.syncDeviceName) · \(timePart)"
        }()

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
            VStack(alignment: .leading, spacing: 11) {
                // Header: Icon + Title + Concise Subtitle | Single Smart Action + Overflow Menu
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: appState.syncBackendKind == .webdav ? "server.rack" : (isEnabled ? "icloud.fill" : "icloud.slash"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(badgeColor)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("多端云同步")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Text(subtitleText)
                            .font(.system(size: 10))
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 8)

                    if isEnabled {
                        HStack(spacing: 6) {
                            Button {
                                commitCloudSyncDraftFields()
                                Task { await appState.smartSyncNow() }
                            } label: {
                                HStack(spacing: 4) {
                                    if appState.isCloudSyncBusy {
                                        ProgressView().controlSize(.mini).scaleEffect(0.68).frame(width: 11, height: 11)
                                    }
                                    Text(appState.isCloudSyncBusy ? "同步中…" : "立即同步")
                                }
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    horizontalPadding: 10,
                                    height: 24
                                )
                            )
                            .font(.system(size: 10.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .focusEffectDisabled()
                            .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                            Menu {
                                Button("上传本机覆盖云端") {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.pushCloudSync(forceOverwrite: true) }
                                }
                                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                                Button("从云端拉取应用") {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.pullAndApplyCloudSync() }
                                }
                                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                                Divider()

                                Button("测试连接") {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.testCloudSyncConnection() }
                                }
                                .disabled(appState.isCloudSyncBusy)

                                if appState.syncBackendKind == .icloudDrive {
                                    Button("在访达中打开同步目录") {
                                        openICloudSyncDirectory()
                                    }

                                    Button("更改 iCloud 目录…") {
                                        chooseICloudSyncDirectory()
                                    }

                                    Button("恢复默认目录") {
                                        draft.draftSyncICloudPath = AppSettings.defaultICloudSyncPath
                                        appState.updateSyncICloudDirectoryPath(AppSettings.defaultICloudSyncPath)
                                    }
                                    .disabled(!appState.isCustomICloudSyncDirectory)
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.secondaryText)
                                    .frame(width: 26, height: 24)
                                    .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(tokens.hairline, lineWidth: 0.65)
                                    )
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("更多云同步操作")
                        }
                    }
                }

                // Backend Selector Row
                HStack(spacing: 10) {
                    Text("同步后端")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)

                    ThemedSegmentedControl(
                        options: SyncBackendKind.allCases,
                        selected: appState.syncBackendKind,
                        tokens: tokens,
                        height: 26,
                        title: { kind in
                            kind == .disabled ? "关闭" : kind.displayName
                        }
                    ) { selected in
                        appState.updateSyncBackendKind(selected)
                        if selected == .icloudDrive {
                            draft.draftSyncICloudPath = appState.syncICloudDirectoryPath
                        } else if selected == .webdav {
                            draft.draftSyncWebDAVURL = appState.syncWebDAVURL
                            draft.draftSyncWebDAVUsername = appState.syncWebDAVUsername
                        }
                    }
                    .frame(width: 300)

                    Spacer(minLength: 0)
                }

                // Backend-Specific Configuration (Ultra-Clean)
                if appState.syncBackendKind == .icloudDrive {
                    cloudSyncICloudStatusStrip(tokens: tokens)
                } else if appState.syncBackendKind == .webdav {
                    cloudSyncWebDAVSection(tokens: tokens)
                } else {
                    Text("开启 iCloud Drive 或 WebDAV 后，可在多台 Mac 间安全同步 App 偏好设置与 sing-box 核心配置（支持 AES-256-GCM 端到端加密）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }

                // Active Backend Sections (Encryption + 2 Primary Switches + Collapsible Advanced)
                if isEnabled {
                    cardDivider(tokens: tokens)

                    cloudSyncEncryptionSection(tokens: tokens)

                    cardDivider(tokens: tokens)

                    cloudSyncScopeSection(tokens: tokens)

                    // Dynamic Alerts (shown only when needed)
                    if let conflict = appState.cloudSyncConflict {
                        cloudSyncConflictStrip(conflict: conflict, tokens: tokens)
                    } else if let pending = appState.pendingRemoteCoreSync {
                        cloudSyncPendingStrip(
                            title: "发现来自「\(pending.deviceName)」的新核心配置（Rev #\(pending.revision) · \(Self.relativeSyncTime(from: pending.updatedAt))）",
                            buttonTitle: "校验并应用",
                            tokens: tokens
                        ) {
                            Task { await appState.applyRemoteCoreConfig() }
                        }
                    } else if let inspection = appState.cloudSyncInspection,
                              let remote = inspection.remoteManifest,
                              (inspection.hasRemoteAppProfileUpdate && appState.syncIncludeAppProfile)
                                || (inspection.hasRemoteCoreConfigUpdate && appState.syncIncludeCoreConfig) {
                        cloudSyncPendingStrip(
                            title: "发现来自「\(remote.deviceName)」的新版本（Rev #\(remote.revision) · \(Self.relativeSyncTime(from: remote.updatedAt))）",
                            buttonTitle: "校验并应用",
                            tokens: tokens
                        ) {
                            Task { await appState.pullAndApplyCloudSync() }
                        }
                    }
                }

                if let fb = appState.cloudSyncFeedback {
                    inlineFeedbackRow(success: true, text: fb, tokens: tokens)
                } else if let err = appState.cloudSyncError {
                    inlineFeedbackRow(success: false, text: err, tokens: tokens)
                }
            }
        }
    }

    private func cloudSyncICloudStatusStrip(tokens: PanelThemeTokens) -> some View {
        let dotColor: Color = appState.isICloudDriveReady ? tokens.goodAccent : tokens.warnAccent
        let statusLabel = appState.isICloudDriveReady
            ? "iCloud Drive · 已就绪"
            : "iCloud Drive · \(appState.iCloudDriveReadyStatus ?? "检测中…")"
        let detailSuffix = appState.isCustomICloudSyncDirectory
            ? " · \(appState.iCloudSyncFolderDisplayName)"
            : ""

        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)

            Text(statusLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text("同 Apple ID 双 Mac 自动同步\(detailSuffix)")
                .font(.system(size: 10))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tokens.segmentWellBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.6)
        )
    }

    private func cloudSyncWebDAVSection(tokens: PanelThemeTokens) -> some View {
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("服务器目录")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 60, alignment: .leading)

                TextField("https://dav.jianguoyun.com/dav/SingBoxMenuBar/", text: $draft.draftSyncWebDAVURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                    .onSubmit {
                        saveAndTestWebDAV()
                    }
            }

            HStack(spacing: 6) {
                Text("用户名")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 60, alignment: .leading)

                TextField("WebDAV 账号（如邮箱或 NAS 用户名）", text: $draft.draftSyncWebDAVUsername)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                    .onSubmit {
                        saveAndTestWebDAV()
                    }
            }

            HStack(spacing: 6) {
                Text("密码")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 60, alignment: .leading)

                SecureField(
                    appState.hasWebDAVPassword ? "已安全存入 Keychain（留空保持不变）" : "应用密码（仅存入本机 Keychain）",
                    text: $draft.draftSyncWebDAVPassword
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10.5, design: .monospaced))
                .onSubmit {
                    saveAndTestWebDAV()
                }

                if appState.hasWebDAVPassword {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tokens.goodAccent)
                            .frame(width: 5.5, height: 5.5)
                        Text("Keychain")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tokens.goodAccent)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tokens.goodAccent.opacity(tokens.isDark ? 0.18 : 0.12), in: Capsule())
                }

                Button("保存并测试") {
                    saveAndTestWebDAV()
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 9, height: 22))
                .font(.system(size: 10, weight: .semibold))
                .fixedSize(horizontal: true, vertical: false)
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || draft.draftSyncWebDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if appState.hasWebDAVPassword {
                    Button("清除", role: .destructive) {
                        do {
                            try appState.clearWebDAVPassword()
                            draft.webdavPasswordFeedback = (true, "已从 Keychain 清除 WebDAV 密码")
                        } catch {
                            draft.webdavPasswordFeedback = (false, error.localizedDescription)
                        }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 22))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                }
            }

            if let fb = draft.webdavPasswordFeedback {
                inlineFeedbackRow(success: fb.success, text: fb.message, tokens: tokens)
            }
        }
    }

    private func saveAndTestWebDAV() {
        appState.updateSyncWebDAVConfig(url: draft.draftSyncWebDAVURL, username: draft.draftSyncWebDAVUsername)
        let pwd = draft.draftSyncWebDAVPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pwd.isEmpty {
            do {
                try appState.saveWebDAVPassword(pwd)
                draft.draftSyncWebDAVPassword = ""
                draft.webdavPasswordFeedback = (true, "WebDAV 凭据已安全存入 Keychain")
            } catch {
                draft.webdavPasswordFeedback = (false, error.localizedDescription)
                return
            }
        }
        Task { await appState.testCloudSyncConnection() }
    }

    private func cloudSyncEncryptionSection(tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            settingsToggleRow(
                title: "端到端加密（AES-256-GCM）",
                subtitle: "两台 Mac 填入相同口令即可自动加解密，云端只存密文",
                isOn: Binding(
                    get: { appState.syncEncryptionEnabled },
                    set: { appState.updateSyncEncryptionEnabled($0) }
                ),
                tokens: tokens
            )

            if appState.syncEncryptionEnabled {
                if appState.hasSyncPassphrase && !draft.isEditingSyncPassphrase {
                    HStack(spacing: 7) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.goodAccent)

                        Text("端到端加密已就绪（口令已存 Keychain）")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        Button("复制口令") {
                            let res = appState.copySyncPassphraseToClipboard()
                            draft.syncPassphraseFeedback = res
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .medium))
                        .focusEffectDisabled()

                        Button("更换") {
                            draft.draftSyncPassphrase = ""
                            draft.syncPassphraseFeedback = nil
                            draft.isEditingSyncPassphrase = true
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .medium))
                        .focusEffectDisabled()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(tokens.segmentWellBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(tokens.hairline, lineWidth: 0.6)
                    )
                } else {
                    HStack(spacing: 6) {
                        SecureField("粘贴另一台 Mac 的同步口令", text: $draft.draftSyncPassphrase)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5, design: .monospaced))
                            .onSubmit {
                                enableDraftSyncPassphrase()
                            }

                        Button("启用") {
                            enableDraftSyncPassphrase()
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 8, height: 22))
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .focusEffectDisabled()
                        .disabled(draft.draftSyncPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(draft.draftSyncPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)

                        Button("一键生成并复制") {
                            let res = appState.generateAndEnableSyncPassphrase()
                            draft.draftSyncPassphrase = ""
                            draft.syncPassphraseFeedback = res
                            if res.success {
                                draft.isEditingSyncPassphrase = false
                            }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 8, height: 22))
                        .font(.system(size: 10, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .focusEffectDisabled()

                        if draft.isEditingSyncPassphrase && appState.hasSyncPassphrase {
                            Button("取消") {
                                draft.draftSyncPassphrase = ""
                                draft.isEditingSyncPassphrase = false
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                        }
                    }
                }

                if let fb = draft.syncPassphraseFeedback {
                    inlineFeedbackRow(success: fb.success, text: fb.message, tokens: tokens)
                }
            }
        }
    }

    private func enableDraftSyncPassphrase() {
        let phrase = draft.draftSyncPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        do {
            try appState.saveSyncPassphrase(phrase)
            draft.draftSyncPassphrase = ""
            draft.isEditingSyncPassphrase = false
            draft.syncPassphraseFeedback = (true, "同步口令已安全存入 Keychain 并启用")
        } catch {
            draft.syncPassphraseFeedback = (false, error.localizedDescription)
        }
    }

    private func cloudSyncScopeSection(tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            settingsToggleRow(
                title: "同步 App 偏好设置",
                subtitle: "主题、分组排序与订阅源，修改后自动后台同步",
                isOn: Binding(
                    get: { appState.syncIncludeAppProfile },
                    set: { appState.updateSyncIncludeAppProfile($0) }
                ),
                tokens: tokens
            )

            settingsToggleRow(
                title: "同步 sing-box 核心配置",
                subtitle: "节点与路由规则，保留本机 API 密钥；本机改动自动推送，远端更新空闲时自动校验重载",
                isOn: Binding(
                    get: { appState.syncIncludeCoreConfig },
                    set: { appState.updateSyncIncludeCoreConfig($0) }
                ),
                tokens: tokens
            )

            if appState.syncIncludeCoreConfig && (!appState.helperInstalled || appState.helperNeedsUpgrade) {
                let helperWarningText = appState.helperInstalled
                    ? "当前守护服务版本（v\(appState.helperStatus?.helperVersion ?? "旧版")）低于 \(HelperConstants.helperVersion)，升级后即可安全同步核心配置"
                    : "尚未安装本机守护服务，安装后即可安全读写核心配置"

                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(tokens.warnAccent)

                    Text(helperWarningText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(2)

                    Spacer(minLength: 4)

                    if appState.helperInstalled {
                        Button(appState.isUpgradingHelper ? "升级中…" : "升级守护服务") {
                            Task { await appState.upgradeHelperIfNeeded() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isUpgradingHelper || appState.isDaemonBusy)
                    } else {
                        Button("一键安装") {
                            Task { await appState.runOneClickSetupWizard() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isRunningSetupWizard || appState.isDaemonBusy)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(tokens.warnAccent.opacity(tokens.isDark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(tokens.warnAccent.opacity(0.32), lineWidth: 0.7)
                )
            }

            DisclosureGroup(isExpanded: $draft.showCloudSyncAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    settingsToggleRow(
                        title: "远端有新核心配置时在空闲时自动校验重载",
                        subtitle: "关闭后仅在顶部提示，需手动点击「校验并应用」",
                        isOn: Binding(
                            get: { appState.syncAutoApplyCoreConfig },
                            set: { appState.updateSyncAutoApplyCoreConfig($0) }
                        ),
                        tokens: tokens,
                        disabled: !appState.syncIncludeCoreConfig
                    )

                    settingsToggleRow(
                        title: "后台自动检查云端更新",
                        subtitle: "目录监听实时感知，外加每 3 分钟轻量兜底检测",
                        isOn: Binding(
                            get: { appState.syncAutoCheckEnabled },
                            set: { appState.updateSyncAutoCheckEnabled($0) }
                        ),
                        tokens: tokens
                    )

                    settingsToggleRow(
                        title: "远端新偏好静默应用",
                        subtitle: "检测到云端偏好变化时自动刷新主题与分组，不中断连接",
                        isOn: Binding(
                            get: { appState.syncAutoApplyAppProfile },
                            set: { appState.updateSyncAutoApplyAppProfile($0) }
                        ),
                        tokens: tokens,
                        disabled: !appState.syncIncludeAppProfile
                    )
                }
                .padding(.top, 6)
            } label: {
                Text("高级选项")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
            }
            .tint(tokens.secondaryText)
        }
    }

    private func cloudSyncConflictStrip(conflict: CloudSyncConflictNotice, tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.warnAccent)
                Text("检测到版本冲突：云端已被「\(conflict.remoteDeviceName)」更新至 Rev #\(conflict.remoteRevision)（\(Self.relativeSyncTime(from: conflict.remoteUpdatedAt))）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)
            }

            HStack(spacing: 7) {
                Button("改用云端覆盖本机") {
                    Task { await appState.pullAndApplyCloudSync() }
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 9, height: 22))
                .font(.system(size: 10, weight: .semibold))
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                Button("仍用本机覆盖云端") {
                    Task { await appState.pushCloudSync(forceOverwrite: true) }
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, horizontalPadding: 9, height: 22))
                .font(.system(size: 10, weight: .semibold))
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tokens.warnAccent.opacity(tokens.isDark ? 0.15 : 0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tokens.warnAccent.opacity(0.36), lineWidth: 0.75)
        )
    }

    private func cloudSyncPendingStrip(
        title: String,
        buttonTitle: String,
        tokens: PanelThemeTokens,
        action: @escaping () -> Void
    ) -> some View {
        let tint = tokens.isHardware ? tokens.hardwareOrange : tokens.primaryAccent
        return HStack(spacing: 8) {
            Image(systemName: "icloud.and.arrow.down.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)

            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(2)

            Spacer(minLength: 4)

            Button(appState.isCloudSyncBusy ? "应用中…" : buttonTitle) {
                action()
            }
            .buttonStyle(
                ThemedPillButtonStyle(
                    tokens: tokens,
                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                    horizontalPadding: 9,
                    height: 22
                )
            )
            .font(.system(size: 10, weight: .semibold))
            .focusEffectDisabled()
            .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(tokens.isDark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.34), lineWidth: 0.75)
        )
    }

    private func commitCloudSyncDraftFields() {
        switch appState.syncBackendKind {
        case .icloudDrive:
            let trimmed = draft.draftSyncICloudPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != appState.syncICloudDirectoryPath {
                appState.updateSyncICloudDirectoryPath(trimmed)
                draft.draftSyncICloudPath = appState.syncICloudDirectoryPath
            }
        case .webdav:
            let trimmedURL = draft.draftSyncWebDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUser = draft.draftSyncWebDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedURL != appState.syncWebDAVURL || trimmedUser != appState.syncWebDAVUsername {
                appState.updateSyncWebDAVConfig(url: trimmedURL, username: trimmedUser)
            }
            let pwd = draft.draftSyncWebDAVPassword.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pwd.isEmpty, (try? appState.saveWebDAVPassword(pwd)) != nil {
                draft.draftSyncWebDAVPassword = ""
            }
        case .disabled:
            break
        }
    }

    private static func relativeSyncTime(from date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        if elapsed < 60 { return "刚刚" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    // MARK: - Tab 4: 订阅与流量 (.subscription)

    private func subscriptionTab(tokens: PanelThemeTokens) -> some View {
        let trimmedNewURL = draft.draftNewSourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isValidNewURL = trimmedNewURL.isEmpty || SubscriptionQuotaService.validateSubscriptionURL(trimmedNewURL) != nil
        let canAddSource = !trimmedNewURL.isEmpty && isValidNewURL

        return VStack(alignment: .leading, spacing: 12) {
            // Top Full-Width Live Panel Preview Card (with instant switches + 2-column preview wells)
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("主面板流量条实时预览")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            Text("切换下方开关立即生效并持久化，预览区同步反映当前主题样式")
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 12) {
                            HStack(spacing: 6) {
                                Text("显示配额条")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { appState.showQuotaBars },
                                        set: { appState.updateShowQuotaBars($0) }
                                    )
                                )
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)
                            }

                            HStack(spacing: 6) {
                                Text("显示会话条")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { appState.showSessionTraffic },
                                        set: { appState.updateShowSessionTraffic($0) }
                                    )
                                )
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 11) {
                        instrumentReadoutWell(tokens: tokens) {
                            subscriptionQuotaPreviewContent(tokens: tokens)
                        }
                        .frame(maxWidth: .infinity)

                        instrumentReadoutWell(tokens: tokens) {
                            sessionTrafficPreviewContent(tokens: tokens)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            // Middle Full-Width Multi-Source VPS List
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        Text("VPS / 订阅流量源（支持多源并行展示）")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                        Spacer()
                        Button {
                            Task { await appState.refreshSubscriptionQuota(force: true) }
                        } label: {
                            HStack(spacing: 5) {
                                if appState.isFetchingSubscriptionQuota {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.7)
                                        .frame(width: 11, height: 11)
                                }
                                Text(appState.isFetchingSubscriptionQuota ? "查询中…" : "立即全部查询")
                            }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 23))
                        .font(.system(size: 10.5, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(!appState.hasEnabledSubscriptionSources || appState.isFetchingSubscriptionQuota)
                        .opacity((!appState.hasEnabledSubscriptionSources || appState.isFetchingSubscriptionQuota) ? 0.45 : 1.0)
                    }

                    if appState.subscriptionSources.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "chart.bar.doc.horizontal")
                                .font(.system(size: 14))
                                .foregroundStyle(tokens.tertiaryText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("尚未配置 VPS 或订阅流量源")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tokens.primaryText)
                                Text("添加后优先通过 HEAD 仅读取 Subscription-Userinfo 响应头（零正文落盘），在主面板以紧凑条展示。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(tokens.secondaryText)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.subscriptionSources.enumerated()), id: \.element.id) { index, source in
                                subscriptionSourceRow(source, tokens: tokens)
                                if index < appState.subscriptionSources.count - 1 {
                                    cardDivider(tokens: tokens)
                                }
                            }
                        }
                        .background(tokens.segmentWellBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tokens.hairline, lineWidth: 0.6)
                        )
                    }
                }
            }

            // Bottom 2-Column Bento: Left Add New Source | Right Global Subscription Keychain Token & Refresh Cadence
            HStack(alignment: .top, spacing: 11) {
                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("添加新流量源")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        TextField("名称（如 US-West-01 / SG-Auto）", text: $draft.draftNewSourceName)
                            .textFieldStyle(.roundedBorder)

                        TextField("订阅地址 URL（http:// 或 https://）", text: $draft.draftNewSourceURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit {
                                if canAddSource { addDraftSubscriptionSource() }
                            }

                        if !isValidNewURL {
                            inlineFeedbackRow(success: false, text: "URL 格式无效：仅支持 http:// 或 https:// 完整地址", tokens: tokens)
                        }

                        HStack {
                            Spacer()
                            Button("添加") {
                                addDraftSubscriptionSource()
                            }
                            .buttonStyle(
                                ThemedPillButtonStyle(
                                    tokens: tokens,
                                    variant: tokens.isHardware ? .hardwareOrange : .prominent,
                                    height: 24
                                )
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(!canAddSource)
                            .opacity(canAddSource ? 1.0 : 0.45)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            Text("全局订阅 Keychain Token")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            keychainStatusBadge(stored: appState.hasStoredSubscriptionToken, tokens: tokens)
                            Spacer()
                        }

                        SecureField("可选 Bearer Token（加密存入 Keychain，永不回显）", text: $draft.draftSubToken)
                            .textFieldStyle(.roundedBorder)

                        HStack(spacing: 7) {
                            Button("存入 Token") {
                                do {
                                    try appState.saveSubscriptionToken(draft.draftSubToken)
                                    draft.draftSubToken = ""
                                    draft.subTokenFeedback = "Token 已加密写入 macOS Keychain"
                                } catch {
                                    draft.subTokenFeedback = error.localizedDescription
                                }
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 23))
                            .font(.system(size: 10.5, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(draft.draftSubToken.isEmpty)
                            .opacity(draft.draftSubToken.isEmpty ? 0.45 : 1.0)

                            if appState.hasStoredSubscriptionToken {
                                Button("清除 Token", role: .destructive) {
                                    try? appState.clearSubscriptionToken()
                                    draft.subTokenFeedback = "已清除 Keychain 中的订阅 Token"
                                }
                                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, height: 23))
                                .font(.system(size: 10.5, weight: .semibold))
                                .focusEffectDisabled()
                            }
                            Spacer()
                        }

                        if let subTokenFeedback = draft.subTokenFeedback {
                            inlineFeedbackRow(success: true, text: subTokenFeedback, tokens: tokens)
                        }

                        cardDivider(tokens: tokens)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("自动刷新频率")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                if let fetched = appState.lastSubscriptionFetchDate {
                                    Text("上次：\(fetched.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(tokens.tertiaryText)
                                }
                            }

                            ThemedSegmentedControl(
                                options: SubscriptionRefreshFrequency.allCases,
                                selected: appState.subscriptionRefreshFrequency,
                                tokens: tokens,
                                height: 24,
                                title: { $0.displayName }
                            ) { freq in
                                appState.updateSubscriptionRefreshFrequency(freq)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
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

    private func subscriptionSourceRow(_ source: SubscriptionSourceConfig, tokens: PanelThemeTokens) -> some View {
        let snapshot = appState.quotaSnapshot(forSourceID: source.id)
        let sourceIndex = appState.subscriptionSources.firstIndex(where: { $0.id == source.id }) ?? 0
        let isFirstSource = sourceIndex == 0
        let isLastSource = sourceIndex >= appState.subscriptionSources.count - 1

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(source.enabled ? tokens.primaryText : tokens.secondaryText)
                        .lineLimit(1)

                    if let snapshot {
                        sourceSnapshotBadge(snapshot, tokens: tokens)
                    } else if !source.enabled {
                        Text("已停用")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.tertiaryText)
                    } else {
                        Text("待查询")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                    }
                }

                Text(source.urlString)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(source.urlString)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    appState.moveSubscriptionSourceUp(id: source.id)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isFirstSource ? tokens.tertiaryText : tokens.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(isFirstSource)
                .accessibilityLabel("上移")
                .help("上移")

                Button {
                    appState.moveSubscriptionSourceDown(id: source.id)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isLastSource ? tokens.tertiaryText : tokens.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("删除此流量源")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
    }

    @ViewBuilder
    private func sourceSnapshotBadge(_ snapshot: SubscriptionQuotaSnapshot, tokens: PanelThemeTokens) -> some View {
        switch snapshot.state {
        case .available(let info):
            let ratio = min(1.0, max(0.0, info.usageRatio))
            let percent = Int(round(ratio * 100.0))
            let tint = tokens.quotaColor(for: ratio)
            Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(info.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(info.totalBytes)) (\(percent)%)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(tint.opacity(tokens.isDark ? 0.18 : 0.13), in: Capsule())
                .foregroundStyle(tint)
        case .loading:
            Text("查询中…")
                .font(.system(size: 9.5))
                .foregroundStyle(tokens.secondaryText)
        case .unavailable:
            Text("无用量头")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.warnAccent)
        case .failed(let msg):
            Text("查询失败")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.dangerAccent)
                .help(msg)
        case .unconfigured:
            EmptyView()
        }
    }

    @ViewBuilder
    private func subscriptionQuotaPreviewContent(tokens: PanelThemeTokens) -> some View {
        let validSnapshots = appState.availableQuotaSnapshots
        let labelColor = tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText
        let valueColor = tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText

        VStack(alignment: .leading, spacing: 7) {
            Text(tokens.isHardware ? "QUOTA PREVIEW" : "订阅流量配额预览")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(labelColor)

            if !appState.showQuotaBars {
                Text("配额进度条已关闭（可在右上方开关开启）。")
                    .font(.system(size: 11))
                    .foregroundStyle(labelColor)
            } else if !validSnapshots.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(validSnapshots) { snapshot in
                        if let info = snapshot.quota {
                            let ratio = min(1.0, max(0.0, info.usageRatio))
                            let percent = Int(round(ratio * 100.0))
                            let expirySuffix: String = {
                                guard let days = info.remainingDays() else { return "" }
                                return days > 0 ? " · 剩 \(days) 天" : " · 已到期"
                            }()

                            VStack(spacing: 4) {
                                HStack(spacing: 4) {
                                    Text("\(snapshot.sourceName)\(expirySuffix)")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(valueColor)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(SubscriptionQuotaInfo.formatCompactGigabytes(info.usedBytes)) / \(SubscriptionQuotaInfo.formatCompactGigabytes(info.totalBytes)) (\(percent)%)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(labelColor)
                                }
                                ThemedMeterBar(
                                    value: ratio,
                                    tokens: tokens,
                                    height: tokens.isHardware ? 6 : 4.5,
                                    segmentCount: 24,
                                    usesDisplaySurfacePalette: tokens.isHardware
                                )
                            }
                        }
                    }
                }
            } else if appState.isFetchingSubscriptionQuota {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 12, height: 12)
                    Text("正在并发查询已启用流量源…")
                        .font(.system(size: 11))
                        .foregroundStyle(labelColor)
                }
            } else if !appState.hasEnabledSubscriptionSources {
                Text("当前未启用任何流量源。")
                    .font(.system(size: 11))
                    .foregroundStyle(labelColor)
            } else {
                let reasonText: String = {
                    if case .failed(let msg) = appState.subscriptionQuotaState {
                        return "查询失败：\(msg)"
                    }
                    if case .unavailable(let reason) = appState.subscriptionQuotaState {
                        return reason
                    }
                    return "尚未获取有效配额，点击下方「立即全部查询」刷新。"
                }()
                Text(reasonText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(labelColor)
            }
        }
    }

    @ViewBuilder
    private func sessionTrafficPreviewContent(tokens: PanelThemeTokens) -> some View {
        let downBytes = max(0, appState.downlinkTotalBytes)
        let upBytes = max(0, appState.uplinkTotalBytes)
        let total = Double(downBytes + upBytes)
        let downRatio = total > 0 ? Double(downBytes) / total : 0.0
        let upRatio = total > 0 ? Double(upBytes) / total : 0.0
        let labelColor = tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText
        let valueColor = tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText

        VStack(alignment: .leading, spacing: 7) {
            Text(tokens.isHardware ? "SESSION TRAFFIC" : "本次会话流量预览")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(labelColor)

            if appState.showSessionTraffic {
                VStack(spacing: 5) {
                    HStack {
                        Text("本次会话")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(labelColor)
                        Spacer()
                        Text("↓ \(SpeedSmoother.formatByteCount(UInt64(downBytes)))  ·  ↑ \(SpeedSmoother.formatByteCount(UInt64(upBytes)))")
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(valueColor)
                    }

                    ThemedMeterBar(
                        primaryRatio: downRatio,
                        secondaryRatio: upRatio,
                        primaryColor: tokens.downloadAccent.opacity(0.90),
                        secondaryColor: tokens.uploadAccent.opacity(0.90),
                        tokens: tokens,
                        height: tokens.isHardware ? 6 : 4.5,
                        segmentCount: 24,
                        usesDisplaySurfacePalette: tokens.isHardware
                    )
                }
            } else {
                Text("本次会话流量条已关闭（可在右上方开关开启）。")
                    .font(.system(size: 11))
                    .foregroundStyle(labelColor)
            }
        }
    }

    // MARK: - Shared Themed Bento Components

    /// Recessed LCD/OLED well in Hardware mode, crisp nested well in Classic/Liquid.
    private func instrumentReadoutWell<Content: View>(
        tokens: PanelThemeTokens,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return content()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if tokens.isHardware {
                    shape
                        .fill(tokens.displaySurfaceGradient)
                        .overlay(shape.strokeBorder(tokens.displayBorder, lineWidth: 0.9))
                } else {
                    shape
                        .fill(tokens.segmentWellBackground)
                        .overlay(shape.strokeBorder(tokens.hairline, lineWidth: 0.6))
                }
            }
    }

    private func statTile(title: String, value: String, tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.secondaryText)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.5)
        )
    }

    private func settingsToggleRow(
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        tokens: PanelThemeTokens,
        disabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(disabled ? tokens.secondaryText : tokens.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(tokens.secondaryText)
                }
            }
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func cardDivider(tokens: PanelThemeTokens) -> some View {
        Rectangle()
            .fill(tokens.hairline)
            .frame(height: 0.6)
    }

    private func inlineFeedbackRow(success: Bool, text: String, tokens: PanelThemeTokens) -> some View {
        let tint: Color = success ? tokens.goodAccent : tokens.dangerAccent
        return HStack(alignment: .top, spacing: 5) {
            Image(systemName: success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(tint)
                .lineLimit(3)
        }
    }

    private func inlineNoticeRow(symbol: String, tint: Color, text: String, tokens: PanelThemeTokens) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(tokens.secondaryText)
                .lineLimit(3)
        }
    }

    private static func displayVersionTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? trimmed : "v\(trimmed)"
    }

    private func keychainStatusBadge(stored: Bool, tokens: PanelThemeTokens) -> some View {
        let label = stored ? "已存储" : "未设置"
        let color: Color = stored ? tokens.goodAccent : tokens.secondaryText
        return Text(label)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(tokens.isDark ? 0.20 : 0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func daemonStatusBadge(tokens: PanelThemeTokens) -> some View {
        let label: String
        let color: Color
        if appState.helperInstalled {
            if appState.helperStatus?.running == true {
                label = "已安装 · 运行中"
                color = tokens.goodAccent
            } else {
                label = "已安装 · 已停止"
                color = tokens.warnAccent
            }
        } else {
            label = "未安装"
            color = tokens.secondaryText
        }
        return Text(label)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(tokens.isDark ? 0.20 : 0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: - Native File & Directory Pickers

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

    private func openICloudSyncDirectory() {
        let raw = draft.draftSyncICloudPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = raw.isEmpty ? appState.syncICloudDirectoryPath : raw
        let expanded = (effective as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func chooseICloudSyncDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择 iCloud Drive 云同步目录"
        let currentExpanded = (appState.syncICloudDirectoryPath as NSString).expandingTildeInPath
        let currentURL = URL(fileURLWithPath: currentExpanded, isDirectory: true)
        if FileManager.default.fileExists(atPath: currentURL.path) {
            panel.directoryURL = currentURL
        } else if FileManager.default.fileExists(atPath: currentURL.deletingLastPathComponent().path) {
            panel.directoryURL = currentURL.deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url {
            draft.draftSyncICloudPath = url.path
            appState.updateSyncICloudDirectoryPath(url.path)
        }
    }
}
