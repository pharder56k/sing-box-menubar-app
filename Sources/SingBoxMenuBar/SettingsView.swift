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
            return appState.appUpdateProgressText ?? L10n.t("panel.banner.updating")
        }
        return L10n.t("settings.app_update.update_now")
    }

    var body: some View {
        let _ = appState.effectiveLanguageCode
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
                .background(OverlayScrollbarConfigurator(isDark: activeTokens.isDark))
            }
        }
        .frame(minWidth: 720, minHeight: 580)
        .foregroundStyle(activeTokens.primaryText)
        .background {
            settingsWindowBackdrop(tokens: activeTokens)
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.colorScheme, appState.resolvedColorScheme)
        .environment(\.locale, appState.effectiveLocale)
    }

    // MARK: - Window Backdrop & Unified Top Chrome Header

    @ViewBuilder
    private func settingsWindowBackdrop(tokens: PanelThemeTokens) -> some View {
        ZStack(alignment: .top) {
            tokens.settingsBackground

            if tokens.isHardware {
                HardwareBrushedMetalOverlay(isDark: tokens.isDark)
            }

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

                    Text(L10n.t("settings.window.title"))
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
                .padding(.bottom, tokens.isLiquid ? 8 : 12)

            // Bottom edge separator or 5pt subtle floating OpticalFiberRibbon in Liquid Kinetic
            if tokens.isLiquid {
                OpticalFiberRibbonView(
                    downlinkBytesPerSecond: appState.smoothedSpeed.downlinkBytesPerSecond,
                    uplinkBytesPerSecond: appState.smoothedSpeed.uplinkBytesPerSecond,
                    isActive: appState.connectionState.isConnected && !reduceMotion,
                    tokens: tokens,
                    height: 5,
                    isSubtle: true
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 7)
            } else {
                Rectangle()
                    .fill(tokens.isHardware ? tokens.chassisBorder : tokens.hairline)
                    .frame(height: tokens.isHardware ? 1.0 : 0.6)
            }
        }
        .background {
            ZStack {
                tokens.topChromeBackground
                if tokens.isHardware {
                    HardwareBrushedMetalOverlay(isDark: tokens.isDark)
                }
            }
        }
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
                return L10n.f("settings.header.status_running", ver, mode)
            case .connecting:
                return L10n.t("status.connecting_ellipsis")
            case .stopped:
                return L10n.t("status.stopped")
            case .disconnected:
                return L10n.t("status.disconnected")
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
                        Text(L10n.t("settings.general.appearance.title"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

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

                    cardDivider(tokens: tokens)

                    // Interface Language Selector (zero-restart hot switch)
                    HStack(alignment: .center, spacing: 12) {
                        Text(L10n.t("settings.general.language.title"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(tokens.primaryText)

                        Spacer(minLength: 8)

                        ThemedSegmentedControl(
                            options: AppLanguage.allCases,
                            selected: appState.appLanguage,
                            tokens: tokens,
                            height: 26,
                            title: { $0.displayName }
                        ) { language in
                            appState.updateAppLanguage(language)
                        }
                        .frame(width: 256)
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

                        HStack(spacing: 10) {
                            Text(L10n.t("settings.general.menubar_speed.title"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(tokens.primaryText)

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
                        .help(L10n.t("settings.general.menubar_speed.help"))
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
                    Text(theme.displayName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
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
                    Text(L10n.t("settings.daemon.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    daemonStatusBadge(tokens: tokens)
                    Spacer(minLength: 4)
                    Button(L10n.t("settings.daemon.refresh")) {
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
                        Text(L10n.t("settings.daemon.not_detected"))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText)
                    }
                }

                if appState.helperInstalled {
                    HStack(spacing: 7) {
                        Button(L10n.t("settings.daemon.start")) {
                            Task { await appState.startCoreService() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 24))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isCoreEffectivelyRunning || appState.isDaemonBusy)
                        .opacity((appState.isCoreEffectivelyRunning || appState.isDaemonBusy) ? 0.45 : 1.0)

                        Button(L10n.t("settings.daemon.stop")) {
                            Task { await appState.stopCoreService() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, height: 24))
                        .font(.system(size: 11, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(!appState.isCoreEffectivelyRunning || appState.isDaemonBusy)
                        .opacity((!appState.isCoreEffectivelyRunning || appState.isDaemonBusy) ? 0.45 : 1.0)

                        Button(L10n.t("settings.daemon.restart")) {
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
                                Text(L10n.t("settings.daemon.running_op"))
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
                                    Text(appState.isRunningSetupWizard ? L10n.t("panel.banner.setup_initializing") : L10n.t("panel.banner.setup_button"))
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
                                .help(L10n.t("settings.daemon.copy_install_cmd"))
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
                        Text(L10n.f("settings.daemon.outdated_banner", outdated))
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
                                Text(appState.isUpgradingHelper ? L10n.t("settings.daemon.upgrading") : L10n.t("settings.daemon.upgrade_button"))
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
                        Text(L10n.f("settings.daemon.external_conflict", appState.externalConflictPIDs.map(String.init).joined(separator: ", ")))
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.warnAccent)
                    }
                }

                cardDivider(tokens: tokens)

                settingsToggleRow(
                    title: L10n.t("settings.daemon.login_item.title"),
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
                        title: L10n.t("settings.daemon.autostart.title"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.phase2DaemonAutostart },
                            set: { appState.updatePhase2DaemonAutostart($0) }
                        ),
                        tokens: tokens
                    )
                    .help(L10n.t("settings.daemon.autostart.help"))
                }
            }
        }
    }

    private func outboundGroupsOrchestratorCard(tokens: PanelThemeTokens) -> some View {
        let allGroups = appState.manageableGroups

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L10n.t("settings.groups.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer(minLength: 4)
                    Button(L10n.t("settings.groups.smart_sort")) {
                        appState.resetGroupOrderToSmartDefault()
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.groupOrder.isEmpty)
                    .opacity(appState.groupOrder.isEmpty ? 0.45 : 1.0)
                    .help(L10n.t("settings.groups.smart_sort.help"))

                    Button(L10n.t("settings.groups.show_all")) {
                        appState.showAllGroups()
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.hiddenGroupTags.isEmpty)
                    .opacity(appState.hiddenGroupTags.isEmpty ? 0.45 : 1.0)
                }

                if allGroups.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "square.stack.3d.up.slash")
                            .font(.system(size: 13))
                            .foregroundStyle(tokens.tertiaryText)
                        Text(appState.connectionState.isConnected ? L10n.t("settings.groups.empty_not_loaded") : L10n.t("settings.groups.empty_disconnected"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tokens.secondaryText)
                        Spacer(minLength: 6)
                        Button(L10n.t("settings.groups.load_now")) {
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

            groupCategoryBadge(group.category, title: group.categoryBadgeTitle, dimmed: isHidden, tokens: tokens)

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
                .help(L10n.t("common.move_up"))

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
                .help(L10n.t("common.move_down"))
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
            .help(isHidden ? L10n.t("settings.groups.show_group.help") : L10n.t("settings.groups.hide_group.help"))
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

    private func groupCategoryBadge(_ category: ProxyGroup.Category, title: String, dimmed: Bool, tokens: PanelThemeTokens) -> some View {
        let tint: Color
        switch category {
        case .manual: tint = tokens.primaryAccent
        case .auto: tint = tokens.downloadAccent
        case .utility: tint = tokens.secondaryText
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
            // Top 2-Column Bento: Left Control API | Right API Secret
            HStack(alignment: .top, spacing: 11) {
                ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 7) {
                            Text(L10n.t("settings.connection.endpoint.title"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)

                            if isValidLoopback {
                                Text(L10n.t("settings.connection.loopback_badge"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(tokens.goodAccent.opacity(tokens.isDark ? 0.20 : 0.14), in: Capsule())
                                    .foregroundStyle(tokens.goodAccent)
                                    .help(L10n.t("settings.connection.loopback.help"))
                            }

                            Spacer(minLength: 4)

                            if let dashboardTarget {
                                Button("Dashboard ↗") {
                                    NSWorkspace.shared.open(dashboardTarget)
                                }
                                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                                .font(.system(size: 10, weight: .medium))
                                .focusEffectDisabled()
                                .help(L10n.f("settings.connection.open_dashboard_help", dashboardTarget.absoluteString))
                            }
                        }

                        TextField("http://127.0.0.1:20124", text: $draft.draftAPIURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .help(L10n.t("settings.connection.loopback.help"))
                            .onChange(of: draft.draftAPIURL) { _, _ in
                                draft.connectionTestStatus = nil
                                draft.apiSaveFeedback = nil
                            }

                        if !isValidLoopback {
                            inlineFeedbackRow(success: false, text: L10n.t("settings.connection.loopback_only"), tokens: tokens)
                        }

                        HStack(spacing: 7) {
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
                                HStack(spacing: 4) {
                                    if draft.isTestingConnection {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.7)
                                            .frame(width: 11, height: 11)
                                    }
                                    Text(draft.isTestingConnection ? L10n.t("settings.connection.testing") : L10n.t("settings.connection.test_button"))
                                }
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                            .font(.system(size: 11, weight: .medium))
                            .focusEffectDisabled()
                            .disabled(!isValidLoopback || draft.isTestingConnection)

                            Button(L10n.t("settings.connection.save_reconnect")) {
                                appState.updateAPIBaseURL(draft.draftAPIURL)
                                appState.reconnect()
                                draft.apiSaveFeedback = L10n.t("settings.connection.saved_reconnecting")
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

                            Button(L10n.t("common.reset_default")) {
                                draft.draftAPIURL = AppSettings.defaultAPIBaseURL
                                draft.connectionTestStatus = nil
                                draft.apiSaveFeedback = nil
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                            .font(.system(size: 11, weight: .medium))
                            .focusEffectDisabled()
                            .disabled(trimmedDraftURL == AppSettings.defaultAPIBaseURL)
                            .opacity(trimmedDraftURL == AppSettings.defaultAPIBaseURL ? 0.45 : 1.0)

                            Spacer(minLength: 0)
                        }

                        if let status = draft.connectionTestStatus {
                            inlineFeedbackRow(success: status.success, text: status.message, tokens: tokens)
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
                            Text(L10n.t("settings.connection.secret.title"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            keychainStatusBadge(stored: appState.hasStoredAPISecret, storedLabel: L10n.t("settings.connection.secret.paired"), tokens: tokens)
                            Spacer(minLength: 4)
                            if appState.hasStoredAPISecret {
                                Button(L10n.t("settings.connection.secret.copy")) {
                                    draft.secretFeedback = appState.copyAPISecretToPasteboard()
                                }
                                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 8, height: 21))
                                .font(.system(size: 10, weight: .medium))
                                .focusEffectDisabled()
                                .help(L10n.t("settings.connection.secret.copy_help"))
                            }
                        }
                        .help(L10n.t("settings.connection.secret.help"))

                        SecureField(L10n.t("settings.connection.secret.placeholder"), text: $draft.draftSecret)
                            .textFieldStyle(.roundedBorder)
                            .help(L10n.t("settings.connection.secret.help"))
                            .onChange(of: draft.draftSecret) { _, _ in
                                draft.secretFeedback = nil
                            }

                        HStack(spacing: 7) {
                            Button(L10n.t("settings.connection.secret.update")) {
                                do {
                                    try appState.saveAPISecret(draft.draftSecret)
                                    draft.draftSecret = ""
                                    draft.secretFeedback = (true, L10n.t("settings.connection.secret.updated_feedback"))
                                    appState.reconnect()
                                } catch {
                                    draft.secretFeedback = (false, error.localizedDescription)
                                }
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 24))
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(draft.draftSecret.isEmpty || appState.isRepairingAPISecret)
                            .opacity((draft.draftSecret.isEmpty || appState.isRepairingAPISecret) ? 0.45 : 1.0)

                            if appState.helperInstalled {
                                Button {
                                    draft.secretFeedback = nil
                                    Task {
                                        let result = await appState.repairLocalAPISecret()
                                        draft.secretFeedback = result
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if appState.isRepairingAPISecret {
                                            ProgressView()
                                                .controlSize(.mini)
                                                .scaleEffect(0.7)
                                                .frame(width: 11, height: 11)
                                        }
                                        Text(
                                            appState.isRepairingAPISecret
                                                ? L10n.t("settings.connection.secret.repairing")
                                                : L10n.t("settings.connection.secret.repair")
                                        )
                                    }
                                }
                                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                                .font(.system(size: 11, weight: .medium))
                                .focusEffectDisabled()
                                .disabled(appState.isRepairingAPISecret || appState.isDaemonBusy)
                                .opacity((appState.isRepairingAPISecret || appState.isDaemonBusy) ? 0.45 : 1.0)
                                .help(L10n.t("settings.connection.secret.repair_help"))
                            }

                            Button(L10n.t("common.clear"), role: .destructive) {
                                draft.showClearSecretConfirmation = true
                            }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .destructive, height: 24))
                            .font(.system(size: 11, weight: .semibold))
                            .focusEffectDisabled()
                            .disabled(!appState.hasStoredAPISecret || appState.isRepairingAPISecret)
                            .opacity((!appState.hasStoredAPISecret || appState.isRepairingAPISecret) ? 0.45 : 1.0)

                            Spacer(minLength: 0)
                        }
                        .confirmationDialog(
                            L10n.t("settings.connection.secret.confirm_clear_title"),
                            isPresented: $draft.showClearSecretConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button(L10n.t("settings.connection.secret.confirm_clear_action"), role: .destructive) {
                                do {
                                    try appState.clearAPISecret()
                                    draft.secretFeedback = (true, L10n.t("settings.connection.secret.cleared_feedback"))
                                    appState.reconnect()
                                } catch {
                                    draft.secretFeedback = (false, error.localizedDescription)
                                }
                            }
                            Button(L10n.t("common.cancel"), role: .cancel) {}
                        } message: {
                            Text(L10n.t("settings.connection.secret.confirm_clear_message"))
                        }

                        if let secretFeedback = draft.secretFeedback {
                            inlineFeedbackRow(success: secretFeedback.success, text: secretFeedback.message, tokens: tokens)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // Bottom Full-Width Terminal Card: Proxy Env Template
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(L10n.t("settings.connection.proxy_env.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .help(L10n.t("settings.connection.proxy_env.help"))

                    TextField("export https_proxy=...", text: $draft.draftProxyEnv, axis: .vertical)
                        .lineLimit(2...3)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .help(L10n.t("settings.connection.proxy_env.help"))
                        .onChange(of: draft.draftProxyEnv) { _, _ in
                            draft.proxyEnvFeedback = nil
                        }

                    HStack(spacing: 8) {
                        if let proxyFeedback = draft.proxyEnvFeedback {
                            inlineFeedbackRow(success: true, text: proxyFeedback, tokens: tokens)
                        }
                        Spacer()

                        Button(L10n.t("settings.connection.proxy_env.copy_test")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(draft.draftProxyEnv, forType: .string)
                            draft.proxyEnvFeedback = L10n.t("settings.connection.proxy_env.copied")
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                        .font(.system(size: 11, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(draft.draftProxyEnv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.t("common.reset_default")) {
                            draft.draftProxyEnv = AppSettings.defaultProxyEnvTemplate
                            draft.proxyEnvFeedback = nil
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                        .font(.system(size: 11, weight: .medium))
                        .focusEffectDisabled()
                        .disabled(draft.draftProxyEnv == AppSettings.defaultProxyEnvTemplate)
                        .opacity(draft.draftProxyEnv == AppSettings.defaultProxyEnvTemplate ? 0.45 : 1.0)

                        Button(L10n.t("settings.connection.proxy_env.save")) {
                            appState.updateProxyEnvTemplate(draft.draftProxyEnv)
                            draft.proxyEnvFeedback = L10n.t("settings.connection.proxy_env.saved")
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
                            Text(L10n.t("settings.core.setup_card.title"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                        }
                        Text(L10n.t("settings.core.setup_card.body"))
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
                                    Text(appState.isRunningSetupWizard ? L10n.t("panel.banner.setup_initializing") : L10n.t("panel.banner.setup_button"))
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
        let completedSteps = appState.coreUpdateSteps.count

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 13, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(L10n.t("settings.core.update.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task { await appState.checkCoreUpdate(force: true) }
                    } label: {
                        Text(appState.isCheckingUpdates ? L10n.t("settings.core.checking") : L10n.t("settings.core.check_now"))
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
                            Text(L10n.f("settings.core.current_running", appState.coreVersion))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(tokens.isHardware ? tokens.displayPrimaryText : tokens.primaryText)
                            Spacer()
                        }
                        if let latest = appState.latestRelease {
                            Text(
                                appState.hasCoreUpdate
                                    ? L10n.f("settings.core.latest_available", latest.tagName)
                                    : L10n.f("settings.core.latest_up_to_date", latest.tagName)
                            )
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(appState.hasCoreUpdate ? tokens.primaryAccent : (tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText))
                        } else {
                            Text(L10n.t("settings.core.latest_unchecked"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.isHardware ? tokens.displayMutedText : tokens.secondaryText)
                        }
                    }
                }

                // Step log disclosure (shown only when an update transaction actually produced logs)
                if !appState.coreUpdateSteps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(draft.showCoreStepsDetail ? L10n.t("settings.core.hide_steps") : L10n.f("settings.core.show_steps", completedSteps)) {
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
                                    ? L10n.f("settings.core.update_to", appState.latestRelease?.tagName ?? L10n.t("settings.core.latest_word"))
                                    : L10n.t("settings.core.reinstall_latest")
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
                        Text(appState.helperStatus?.backupVersion.map { L10n.f("settings.core.rollback_version", $0) } ?? L10n.t("settings.core.rollback"))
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
                    Text(L10n.t("settings.core.check_frequency"))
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
                    title: L10n.t("settings.core.show_update_dot"),
                    subtitle: nil,
                    isOn: Binding(
                        get: { appState.showUpdateBadge },
                        set: { appState.updateShowUpdateBadge($0) }
                    ),
                    tokens: tokens
                )

                settingsToggleRow(
                    title: L10n.t("settings.core.auto_update.title"),
                    subtitle: nil,
                    isOn: Binding(
                        get: { appState.coreAutoUpdateEnabled },
                        set: { appState.updateCoreAutoUpdateEnabled($0) }
                    ),
                    tokens: tokens
                )
                .help(L10n.t("settings.core.auto_update.help"))

                if appState.coreAutoUpdateEnabled && !appState.helperInstalled {
                    inlineNoticeRow(
                        symbol: "exclamationmark.circle.fill",
                        tint: tokens.warnAccent,
                        text: L10n.t("settings.core.auto_update.needs_helper"),
                        tokens: tokens
                    )
                }

                if let pendingCore = appState.pendingAutoCoreUpdateVersion {
                    inlineNoticeRow(
                        symbol: "clock.arrow.circlepath",
                        tint: tokens.primaryAccent,
                        text: L10n.f("settings.update.pending_idle", Self.displayVersionTag(pendingCore)),
                        tokens: tokens
                    )
                }

                if let failedCore = appState.coreAutoUpdateFailedVersion {
                    inlineNoticeRow(
                        symbol: "exclamationmark.triangle.fill",
                        tint: tokens.warnAccent,
                        text: L10n.f("settings.core.auto_update.failed_notice", Self.displayVersionTag(failedCore)),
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
                    Text(L10n.t("settings.app_update.title"))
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
                            Text(appState.appUpdateCheckState == .checking ? L10n.t("settings.core.checking") : L10n.t("settings.app_update.check"))
                        }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 21))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(appState.appUpdateCheckState == .checking)

                    Button(L10n.t("settings.app_update.changelog")) {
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
                        Text(L10n.t("settings.app_update.highlights"))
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
                            Button(L10n.t("settings.app_update.full_changelog")) {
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
                    title: L10n.t("settings.app_update.auto_check.title"),
                    subtitle: nil,
                    isOn: Binding(
                        get: { appState.appAutoCheckEnabled },
                        set: { appState.updateAppAutoCheckEnabled($0) }
                    ),
                    tokens: tokens
                )
                .help(L10n.t("settings.app_update.auto_check.help"))

                settingsToggleRow(
                    title: L10n.t("settings.app_update.auto_install.title"),
                    subtitle: nil,
                    isOn: Binding(
                        get: { appState.appAutoInstallEnabled },
                        set: { appState.updateAppAutoInstallEnabled($0) }
                    ),
                    tokens: tokens
                )
                .help(L10n.t("settings.app_update.auto_install.help"))

                if appState.appAutoInstallEnabled
                    && !(appState.helperInstalled
                        && AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: appState.helperStatus?.helperVersion)) {
                    inlineNoticeRow(
                        symbol: "exclamationmark.circle.fill",
                        tint: tokens.warnAccent,
                        text: L10n.t("settings.app_update.auto_install.needs_helper"),
                        tokens: tokens
                    )
                }

                if let pendingApp = appState.pendingAutoAppInstallVersion {
                    inlineNoticeRow(
                        symbol: "clock.arrow.circlepath",
                        tint: tokens.primaryAccent,
                        text: L10n.f("settings.update.pending_idle", Self.displayVersionTag(pendingApp)),
                        tokens: tokens
                    )
                }

                if let failedApp = appState.appAutoInstallFailedVersion {
                    inlineNoticeRow(
                        symbol: "exclamationmark.triangle.fill",
                        tint: tokens.warnAccent,
                        text: L10n.f("settings.app_update.auto_install.failed_notice", Self.displayVersionTag(failedApp)),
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
                    if appState.appUpdateCheckState == .checking { return L10n.t("settings.app_update.pill_checking") }
                    if appState.latestAppUpdate != nil { return L10n.t("settings.app_update.pill_up_to_date") }
                    return L10n.t("settings.app_update.pill_current")
                }()

                Text(pillText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tokens.goodAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(tokens.goodAccent.opacity(tokens.isDark ? 0.18 : 0.13), in: Capsule())

                Spacer(minLength: 6)

                if let published = appState.latestAppUpdate?.publishedAt {
                    Text(published.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.effectiveLocale)))
                        .font(.system(size: 10))
                        .foregroundStyle(mutedLabelColor)
                        .lineLimit(1)
                } else if let lastChecked = appState.lastAppUpdateCheckDate {
                    Text(L10n.f("settings.app_update.checked_at", Self.relativeSyncTime(from: lastChecked)))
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
                    .overlay(
                        HardwareDisplaySheenOverlay(isDark: tokens.isDark)
                            .clipShape(shape)
                    )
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
                    Text(L10n.t("settings.ruleset.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tokens.primaryText)
                    Spacer()
                    if !appState.helperInstalled {
                        Text(L10n.t("settings.ruleset.read_only"))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tokens.secondaryText)
                    }
                }

                HStack(spacing: 5) {
                    TextField(L10n.t("settings.ruleset.config_path_placeholder"), text: $draft.draftConfigPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5, design: .monospaced))
                        .onSubmit { commitDraftConfigPath() }

                    if isDirtyPath {
                        Button(L10n.t("common.apply")) { commitDraftConfigPath() }
                            .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 7, height: 22))
                            .font(.system(size: 10, weight: .semibold))
                            .focusEffectDisabled()
                    }

                    Button(L10n.t("common.choose_ellipsis")) { chooseConfigFile() }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 22))
                        .font(.system(size: 10, weight: .medium))
                        .focusEffectDisabled()

                    Button(L10n.t("common.refresh")) {
                        commitDraftConfigPath()
                        Task { await appState.refreshRuleSetInspection() }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 7, height: 22))
                    .font(.system(size: 10, weight: .medium))
                    .focusEffectDisabled()
                }

                if let report = appState.ruleSetReport {
                    let countTile: (title: String, value: String) = {
                        if report.hasMixedTypes {
                            return (
                                L10n.t("settings.ruleset.mixed_rules"),
                                L10n.f("settings.ruleset.mixed_count_value", report.remoteCount, report.localCount)
                            )
                        } else if report.remoteCount > 0 {
                            return (L10n.t("settings.ruleset.remote_rules"), "\(report.remoteCount)")
                        } else if report.localCount > 0 {
                            return (L10n.t("settings.ruleset.local_rules"), "\(report.localCount)")
                        } else {
                            return (L10n.t("settings.ruleset.mixed_rules"), "0")
                        }
                    }()

                    let autoUpdateValue: String = {
                        guard let dominant = report.dominantRemoteUpdateInterval else {
                            return "—"
                        }
                        let formatted = RuleSetInspector.formatUpdateInterval(dominant)
                        return report.hasUniformRemoteUpdateInterval
                            ? formatted
                            : L10n.f("settings.ruleset.auto_update_mixed", formatted)
                    }()

                    let cacheValue: String = {
                        guard report.cacheFile.exists else {
                            return report.cacheFile.enabled
                                ? L10n.t("settings.ruleset.cache_not_generated")
                                : L10n.t("settings.ruleset.cache_disabled")
                        }
                        let sizeText = report.cacheFile.fileSizeBytes.map { SpeedSmoother.formatByteCount($0) }
                            ?? L10n.t("settings.ruleset.cache_present")
                        if let modified = report.cacheFile.lastModified {
                            return "\(sizeText) · \(Self.compactCacheTimestamp(from: modified))"
                        }
                        return sizeText
                    }()

                    let cacheHelp: String = {
                        if let modified = report.cacheFile.lastModified {
                            return L10n.f(
                                "settings.ruleset.cache_path_time_help",
                                report.cacheFile.resolvedPath,
                                Self.exactCacheTimestamp(from: modified)
                            )
                        }
                        return L10n.f("settings.ruleset.cache_path_help", report.cacheFile.resolvedPath)
                    }()

                    HStack(spacing: 6) {
                        statTile(title: countTile.title, value: countTile.value, tokens: tokens)
                        statTile(title: L10n.t("settings.ruleset.auto_update"), value: autoUpdateValue, tokens: tokens)
                        statTile(title: "cache.db", value: cacheValue, tokens: tokens)
                            .help(cacheHelp)
                    }

                    if report.entries.isEmpty {
                        Text(L10n.t("settings.ruleset.empty"))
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
                                    if report.hasMixedTypes {
                                        Text(entry.type)
                                            .font(.system(size: 9, weight: .semibold))
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 1)
                                            .background(
                                                (entry.isRemote ? tokens.downloadAccent : tokens.secondaryText).opacity(0.14),
                                                in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            )
                                            .foregroundStyle(entry.isRemote ? tokens.downloadAccent : tokens.secondaryText)
                                    }
                                    if report.isNonDefaultInterval(for: entry),
                                       let customInterval = entry.updateInterval?.trimmingCharacters(in: .whitespacesAndNewlines),
                                       !customInterval.isEmpty {
                                        Text("↻ \(customInterval)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(tokens.secondaryText)
                                            .help(
                                                L10n.f(
                                                    "settings.ruleset.custom_interval.help",
                                                    RuleSetInspector.formatUpdateInterval(customInterval)
                                                )
                                            )
                                    }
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
                                Text(L10n.f("settings.ruleset.total_count", report.entries.count))
                                    .font(.system(size: 10))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                Button(draft.showAllRuleSets ? L10n.t("settings.ruleset.collapse_top12") : L10n.f("settings.ruleset.expand_all", report.entries.count)) {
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

                HStack(alignment: .center, spacing: 10) {
                    Button {
                        Task { await appState.performRuleSetRefresh() }
                    } label: {
                        HStack(spacing: 5) {
                            if appState.isDaemonBusy {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.68)
                                    .frame(width: 11, height: 11)
                            }
                            Text(appState.isDaemonBusy ? L10n.t("settings.ruleset.refreshing") : L10n.t("settings.ruleset.refresh_now"))
                        }
                    }
                    .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, height: 24))
                    .font(.system(size: 10.5, weight: .medium))
                    .focusEffectDisabled()
                    .disabled(!appState.helperInstalled || appState.isDaemonBusy)
                    .opacity((!appState.helperInstalled || appState.isDaemonBusy) ? 0.45 : 1.0)
                    .help(L10n.t("settings.ruleset.refresh_now.help"))

                    if let report = appState.ruleSetReport, report.remoteCount > 0 {
                        let nonPresetTag = "__current_custom__"
                        let canEditRuleSetInterval = appState.helperInstalled
                            && appState.helperSupportsRuleSetIntervalUpdate
                            && appState.isViewingManagedRuleSetConfig
                            && !appState.isDaemonBusy

                        let autoUpdateHelp: String = {
                            if !appState.helperInstalled {
                                return L10n.t("settings.ruleset.auto_update.help_no_helper")
                            }
                            if !appState.helperSupportsRuleSetIntervalUpdate {
                                let ver = appState.helperStatus?.helperVersion ?? L10n.t("common.legacy_version")
                                return L10n.f("settings.ruleset.auto_update.help_helper_outdated", ver)
                            }
                            if !appState.isViewingManagedRuleSetConfig {
                                return L10n.t("settings.ruleset.auto_update.help_unmanaged_config")
                            }
                            if appState.isDaemonBusy {
                                return L10n.t("settings.ruleset.auto_update.help_busy")
                            }
                            return L10n.t("settings.ruleset.auto_update.help")
                        }()

                        let matchedPresetRawValue: String? = {
                            guard report.hasUniformRemoteUpdateInterval,
                                  let dominant = report.dominantRemoteUpdateInterval,
                                  RuleSetUpdateIntervalPreset(rawValue: dominant) != nil else {
                                return nil
                            }
                            return dominant
                        }()

                        let customOptionLabel: String? = {
                            guard matchedPresetRawValue == nil else { return nil }
                            if let dominant = report.dominantRemoteUpdateInterval {
                                let formatted = RuleSetInspector.formatUpdateInterval(dominant)
                                return report.hasUniformRemoteUpdateInterval
                                    ? formatted
                                    : L10n.f("settings.ruleset.interval_mixed_option", formatted)
                            }
                            return L10n.t("settings.ruleset.interval_unspecified")
                        }()

                        let intervalSelection = Binding<String>(
                            get: { matchedPresetRawValue ?? nonPresetTag },
                            set: { newValue in
                                guard canEditRuleSetInterval, newValue != nonPresetTag else { return }
                                let isAlreadyUniformTarget = report.hasUniformRemoteUpdateInterval
                                    && report.dominantRemoteUpdateInterval == newValue
                                guard !isAlreadyUniformTarget else { return }
                                Task { await appState.setRuleSetUpdateInterval(newValue) }
                            }
                        )

                        HStack(spacing: 5) {
                            Text(L10n.t("settings.ruleset.interval_label"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(tokens.secondaryText)
                                .lineLimit(1)

                            Picker("", selection: intervalSelection) {
                                if let customOptionLabel {
                                    Text(customOptionLabel)
                                        .tag(nonPresetTag)
                                    Divider()
                                }
                                ForEach(RuleSetUpdateIntervalPreset.allCases) { preset in
                                    Text(preset.localizedTitle())
                                        .tag(preset.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!canEditRuleSetInterval)
                        }
                        .help(autoUpdateHelp)
                    }

                    Spacer(minLength: 6)

                    if let cache = appState.ruleSetReport?.cacheFile,
                       cache.exists,
                       let modified = cache.lastModified {
                        let ts = Self.compactCacheTimestamp(from: modified)
                        let statusText = Calendar.current.isDateInToday(modified)
                            ? L10n.f("settings.ruleset.last_refreshed_today", ts)
                            : L10n.f("settings.ruleset.last_refreshed_other_day", ts)
                        Text(statusText)
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(tokens.secondaryText)
                            .lineLimit(1)
                            .help(Self.exactCacheTimestamp(from: modified))
                    }
                }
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
                timePart = L10n.f("settings.sync.last_synced", Self.relativeSyncTime(from: syncedAt))
            } else {
                timePart = L10n.t("settings.sync.never_synced")
            }
            if appState.isFullAutoBidirectionalSyncActive {
                return L10n.f("settings.sync.auto_running_subtitle", timePart)
            }
            return L10n.f("settings.sync.device_subtitle", appState.syncDeviceName, timePart)
        }()

        return ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
            VStack(alignment: .leading, spacing: 11) {
                // Header: Icon + Title + Concise Subtitle | Single Smart Action + Overflow Menu
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: appState.syncBackendKind == .webdav ? "server.rack" : (isEnabled ? "icloud.fill" : "icloud.slash"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(badgeColor)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("settings.sync.title"))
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
                                    Text(appState.isCloudSyncBusy ? L10n.t("settings.sync.syncing") : L10n.t("settings.sync.sync_now"))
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
                                Button(L10n.t("settings.sync.menu.push_overwrite")) {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.pushCloudSync(forceOverwrite: true) }
                                }
                                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                                Button(L10n.t("settings.sync.menu.pull_apply")) {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.pullAndApplyCloudSync() }
                                }
                                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                                Divider()

                                Button(L10n.t("settings.connection.test_button")) {
                                    commitCloudSyncDraftFields()
                                    Task { await appState.testCloudSyncConnection() }
                                }
                                .disabled(appState.isCloudSyncBusy)

                                if appState.syncBackendKind == .icloudDrive {
                                    Button(L10n.t("settings.sync.menu.open_in_finder")) {
                                        openICloudSyncDirectory()
                                    }

                                    Button(L10n.t("settings.sync.menu.change_icloud_dir")) {
                                        chooseICloudSyncDirectory()
                                    }

                                    Button(L10n.t("settings.sync.menu.reset_default_dir")) {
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
                            .help(L10n.t("settings.sync.menu.more_help"))
                        }
                    }
                }

                // Backend Selector Row
                HStack(spacing: 10) {
                    Text(L10n.t("settings.sync.backend"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tokens.secondaryText)

                    ThemedSegmentedControl(
                        options: SyncBackendKind.allCases,
                        selected: appState.syncBackendKind,
                        tokens: tokens,
                        height: 26,
                        title: { kind in
                            kind == .disabled ? L10n.t("settings.sync.backend_off") : kind.displayName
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
                .help(L10n.t("settings.sync.disabled.help"))

                // Backend-Specific Configuration (Ultra-Clean)
                if appState.syncBackendKind == .icloudDrive {
                    cloudSyncICloudStatusStrip(tokens: tokens)
                } else if appState.syncBackendKind == .webdav {
                    cloudSyncWebDAVSection(tokens: tokens)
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
                            title: L10n.f("settings.sync.pending_core_title", pending.deviceName, pending.revision, Self.relativeSyncTime(from: pending.updatedAt)),
                            buttonTitle: L10n.t("panel.banner.verify_and_apply"),
                            tokens: tokens
                        ) {
                            Task { await appState.applyRemoteCoreConfig() }
                        }
                    } else if let inspection = appState.cloudSyncInspection,
                              let remote = inspection.remoteManifest,
                              (inspection.hasRemoteAppProfileUpdate && appState.syncIncludeAppProfile)
                                || (inspection.hasRemoteCoreConfigUpdate && appState.syncIncludeCoreConfig) {
                        cloudSyncPendingStrip(
                            title: L10n.f("settings.sync.pending_version_title", remote.deviceName, remote.revision, Self.relativeSyncTime(from: remote.updatedAt)),
                            buttonTitle: L10n.t("panel.banner.verify_and_apply"),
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
            ? L10n.t("settings.sync.icloud_ready")
            : L10n.f("settings.sync.icloud_status", appState.iCloudDriveReadyStatus ?? L10n.t("settings.core.checking"))

        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)

            Text(statusLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.primaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            if appState.isCustomICloudSyncDirectory {
                Text(appState.iCloudSyncFolderDisplayName)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(tokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tokens.segmentWellBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.6)
        )
        .help(L10n.t("settings.sync.icloud.help"))
    }

    private func cloudSyncWebDAVSection(tokens: PanelThemeTokens) -> some View {
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L10n.t("settings.sync.webdav.url"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 68, alignment: .leading)

                TextField("https://dav.jianguoyun.com/dav/SingBoxMenuBar/", text: $draft.draftSyncWebDAVURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                    .onSubmit {
                        saveAndTestWebDAV()
                    }
            }

            HStack(spacing: 6) {
                Text(L10n.t("settings.sync.webdav.username"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 68, alignment: .leading)

                TextField(L10n.t("settings.sync.webdav.username_placeholder"), text: $draft.draftSyncWebDAVUsername)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                    .onSubmit {
                        saveAndTestWebDAV()
                    }
            }

            HStack(spacing: 6) {
                Text(L10n.t("settings.sync.webdav.password"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tokens.secondaryText)
                    .frame(width: 68, alignment: .leading)

                SecureField(
                    appState.hasWebDAVPassword ? L10n.t("settings.sync.webdav.password_stored") : L10n.t("settings.sync.webdav.password_placeholder"),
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

                Button(L10n.t("settings.sync.webdav.save_test")) {
                    saveAndTestWebDAV()
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 9, height: 22))
                .font(.system(size: 10, weight: .semibold))
                .fixedSize(horizontal: true, vertical: false)
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || draft.draftSyncWebDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if appState.hasWebDAVPassword {
                    Button(L10n.t("common.clear"), role: .destructive) {
                        do {
                            try appState.clearWebDAVPassword()
                            draft.webdavPasswordFeedback = (true, L10n.t("settings.sync.webdav.password_cleared"))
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
                draft.webdavPasswordFeedback = (true, L10n.t("settings.sync.webdav.password_saved"))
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
                title: L10n.t("settings.sync.encryption.title"),
                subtitle: nil,
                isOn: Binding(
                    get: { appState.syncEncryptionEnabled },
                    set: { appState.updateSyncEncryptionEnabled($0) }
                ),
                tokens: tokens
            )
            .help(appState.syncIncludeCoreConfig
                ? L10n.t("sync_error.encryption_required_for_core_config")
                : L10n.t("settings.sync.encryption.help"))

            if appState.syncEncryptionEnabled {
                if appState.hasSyncPassphrase && !draft.isEditingSyncPassphrase {
                    HStack(spacing: 7) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tokens.goodAccent)

                        Text(L10n.t("settings.sync.passphrase.ready"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(tokens.primaryText)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        Button(L10n.t("settings.sync.passphrase.copy")) {
                            let res = appState.copySyncPassphraseToClipboard()
                            draft.syncPassphraseFeedback = res
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .standard, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .medium))
                        .focusEffectDisabled()

                        Button(L10n.t("settings.sync.passphrase.change")) {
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
                        SecureField(L10n.t("settings.sync.passphrase.placeholder"), text: $draft.draftSyncPassphrase)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5, design: .monospaced))
                            .onSubmit {
                                enableDraftSyncPassphrase()
                            }

                        Button(L10n.t("settings.sync.passphrase.enable")) {
                            enableDraftSyncPassphrase()
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 8, height: 22))
                        .font(.system(size: 10, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .focusEffectDisabled()
                        .disabled(draft.draftSyncPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(draft.draftSyncPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)

                        Button(L10n.t("settings.sync.passphrase.generate")) {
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
                            Button(L10n.t("common.cancel")) {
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
            draft.syncPassphraseFeedback = (true, L10n.t("settings.sync.passphrase.saved_enabled"))
        } catch {
            draft.syncPassphraseFeedback = (false, error.localizedDescription)
        }
    }

    private func cloudSyncScopeSection(tokens: PanelThemeTokens) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            settingsToggleRow(
                title: L10n.t("settings.sync.scope.app_profile.title"),
                subtitle: nil,
                isOn: Binding(
                    get: { appState.syncIncludeAppProfile },
                    set: { appState.updateSyncIncludeAppProfile($0) }
                ),
                tokens: tokens
            )
            .help(L10n.t("settings.sync.scope.app_profile.help"))

            settingsToggleRow(
                title: L10n.t("settings.sync.scope.core_config.title"),
                subtitle: nil,
                isOn: Binding(
                    get: { appState.syncIncludeCoreConfig },
                    set: { appState.updateSyncIncludeCoreConfig($0) }
                ),
                tokens: tokens
            )
            .help(L10n.t("settings.sync.scope.core_config.help"))

            if appState.syncIncludeCoreConfig && (!appState.helperInstalled || appState.helperNeedsUpgrade) {
                let helperWarningText = appState.helperInstalled
                    ? L10n.f("settings.sync.helper_outdated_warning", appState.helperStatus?.helperVersion ?? L10n.t("common.legacy_version"), HelperConstants.helperVersion)
                    : L10n.t("settings.sync.helper_uninstalled_warning")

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
                        Button(appState.isUpgradingHelper ? L10n.t("settings.daemon.upgrading") : L10n.t("settings.daemon.upgrade_button")) {
                            Task { await appState.upgradeHelperIfNeeded() }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 8, height: 21))
                        .font(.system(size: 10, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(appState.isUpgradingHelper || appState.isDaemonBusy)
                    } else {
                        Button(L10n.t("settings.sync.one_click_install")) {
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
                        title: L10n.t("settings.sync.adv.auto_apply_core.title"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.syncAutoApplyCoreConfig },
                            set: { appState.updateSyncAutoApplyCoreConfig($0) }
                        ),
                        tokens: tokens,
                        disabled: !appState.syncIncludeCoreConfig
                    )
                    .help(L10n.t("settings.sync.adv.auto_apply_core.help"))

                    settingsToggleRow(
                        title: L10n.t("settings.sync.adv.auto_check.title"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.syncAutoCheckEnabled },
                            set: { appState.updateSyncAutoCheckEnabled($0) }
                        ),
                        tokens: tokens
                    )
                    .help(L10n.t("settings.sync.adv.auto_check.help"))

                    settingsToggleRow(
                        title: L10n.t("settings.sync.adv.auto_apply_app.title"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.syncAutoApplyAppProfile },
                            set: { appState.updateSyncAutoApplyAppProfile($0) }
                        ),
                        tokens: tokens,
                        disabled: !appState.syncIncludeAppProfile
                    )
                    .help(L10n.t("settings.sync.adv.auto_apply_app.help"))
                }
                .padding(.top, 6)
            } label: {
                Text(L10n.t("settings.sync.adv.title"))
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
                Text(L10n.f("settings.sync.conflict_title", conflict.remoteDeviceName, conflict.remoteRevision, Self.relativeSyncTime(from: conflict.remoteUpdatedAt)))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tokens.primaryText)
                    .lineLimit(2)
            }

            HStack(spacing: 7) {
                Button(L10n.t("settings.sync.conflict.use_remote")) {
                    Task { await appState.pullAndApplyCloudSync() }
                }
                .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, horizontalPadding: 9, height: 22))
                .font(.system(size: 10, weight: .semibold))
                .focusEffectDisabled()
                .disabled(appState.isCloudSyncBusy || appState.isDaemonBusy)

                Button(L10n.t("settings.sync.conflict.use_local")) {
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

            Button(appState.isCloudSyncBusy ? L10n.t("panel.banner.applying") : buttonTitle) {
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
        if elapsed < 60 { return L10n.t("common.just_now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.effectiveLocale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static func compactCacheTimestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd HH:mm"
        return formatter.string(from: date)
    }

    private static func exactCacheTimestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    // MARK: - Tab 4: 订阅与流量 (.subscription)

    private func subscriptionTab(tokens: PanelThemeTokens) -> some View {
        let trimmedNewURL = draft.draftNewSourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isValidNewURL = trimmedNewURL.isEmpty || SubscriptionQuotaService.validateSubscriptionURL(trimmedNewURL) != nil
        let canAddSource = !trimmedNewURL.isEmpty && isValidNewURL

        return VStack(alignment: .leading, spacing: 12) {
            // Top Full-Width Live Panel Preview Card (with instant switches + conditional preview wells)
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 13) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .center, spacing: 14) {
                        Text(L10n.t("settings.sub.preview.title"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        Spacer(minLength: 8)

                        HStack(spacing: 12) {
                            HStack(spacing: 6) {
                                Text(L10n.t("settings.sub.show_quota_bars"))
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
                                Text(L10n.t("settings.sub.show_session_bar"))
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

                    if appState.showQuotaBars || appState.showSessionTraffic {
                        HStack(alignment: .top, spacing: 11) {
                            if appState.showQuotaBars {
                                instrumentReadoutWell(tokens: tokens) {
                                    subscriptionQuotaPreviewContent(tokens: tokens)
                                }
                                .frame(maxWidth: .infinity)
                            }

                            if appState.showSessionTraffic {
                                instrumentReadoutWell(tokens: tokens) {
                                    sessionTrafficPreviewContent(tokens: tokens)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }

            // Middle Full-Width Multi-Source VPS List
            ThemedSurfaceCard(tokens: tokens, horizontalPadding: 14, verticalPadding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        Text(L10n.t("settings.sub.sources.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)
                            .help(L10n.t("settings.sub.sources.help"))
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
                                Text(appState.isFetchingSubscriptionQuota ? L10n.t("settings.sub.querying") : L10n.t("settings.sub.query_all"))
                            }
                        }
                        .buttonStyle(ThemedPillButtonStyle(tokens: tokens, variant: .prominent, height: 23))
                        .font(.system(size: 10.5, weight: .semibold))
                        .focusEffectDisabled()
                        .disabled(!appState.hasEnabledSubscriptionSources || appState.isFetchingSubscriptionQuota)
                        .opacity((!appState.hasEnabledSubscriptionSources || appState.isFetchingSubscriptionQuota) ? 0.45 : 1.0)
                    }

                    if appState.subscriptionSources.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "chart.bar.doc.horizontal")
                                .font(.system(size: 13))
                                .foregroundStyle(tokens.tertiaryText)
                            Text(L10n.t("settings.sub.sources.empty_title"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.secondaryText)
                            Spacer()
                        }
                        .padding(10)
                        .background(tokens.segmentWellBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .help(L10n.t("settings.sub.sources.help"))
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
                        Text(L10n.t("settings.sub.add.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.primaryText)

                        TextField(L10n.t("settings.sub.add.name_placeholder"), text: $draft.draftNewSourceName)
                            .textFieldStyle(.roundedBorder)

                        TextField(L10n.t("settings.sub.add.url_placeholder"), text: $draft.draftNewSourceURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit {
                                if canAddSource { addDraftSubscriptionSource() }
                            }

                        if !isValidNewURL {
                            inlineFeedbackRow(success: false, text: L10n.t("settings.sub.add.invalid_url"), tokens: tokens)
                        }

                        HStack {
                            Spacer()
                            Button(L10n.t("common.add")) {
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
                            Text(L10n.t("settings.sub.token.title"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.primaryText)
                            keychainStatusBadge(stored: appState.hasStoredSubscriptionToken, tokens: tokens)
                            Spacer()
                        }
                        .help(L10n.t("settings.sub.token.help"))

                        SecureField(L10n.t("settings.sub.token.placeholder"), text: $draft.draftSubToken)
                            .textFieldStyle(.roundedBorder)
                            .help(L10n.t("settings.sub.token.help"))

                        HStack(spacing: 7) {
                            Button(L10n.t("settings.sub.token.save")) {
                                do {
                                    try appState.saveSubscriptionToken(draft.draftSubToken)
                                    draft.draftSubToken = ""
                                    draft.subTokenFeedback = L10n.t("settings.sub.token.saved_feedback")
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
                                Button(L10n.t("settings.sub.token.clear"), role: .destructive) {
                                    try? appState.clearSubscriptionToken()
                                    draft.subTokenFeedback = L10n.t("settings.sub.token.cleared_feedback")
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
                                Text(L10n.t("settings.sub.refresh_freq"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tokens.secondaryText)
                                Spacer()
                                if let fetched = appState.lastSubscriptionFetchDate {
                                    Text(L10n.f("settings.sub.last_fetched", fetched.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.effectiveLocale))))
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
        draft.subTokenFeedback = L10n.t("settings.sub.added_querying")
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
                        Text(L10n.t("settings.sub.status_disabled"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.tertiaryText)
                    } else {
                        Text(L10n.t("settings.sub.status_pending"))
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
                .accessibilityLabel(L10n.t("common.move_up"))
                .help(L10n.t("common.move_up"))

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
                .accessibilityLabel(L10n.t("common.move_down"))
                .help(L10n.t("common.move_down"))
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
            .help(L10n.t("settings.sub.delete_source_help"))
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
            Text(L10n.t("settings.sub.querying"))
                .font(.system(size: 9.5))
                .foregroundStyle(tokens.secondaryText)
        case .unavailable:
            Text(L10n.t("settings.sub.status_no_header"))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tokens.warnAccent)
        case .failed(let msg):
            Text(L10n.t("settings.sub.status_failed"))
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
            Text(tokens.isHardware ? "QUOTA PREVIEW" : L10n.t("settings.sub.quota_preview_title"))
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(labelColor)

            if !validSnapshots.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(validSnapshots) { snapshot in
                        if let info = snapshot.quota {
                            let ratio = min(1.0, max(0.0, info.usageRatio))
                            let percent = Int(round(ratio * 100.0))
                            let expirySuffix: String = {
                                guard let days = info.remainingDays() else { return "" }
                                return days > 0 ? L10n.f("panel.quota.days_left", days) : L10n.t("panel.quota.expired")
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
                    Text(L10n.t("settings.sub.querying_enabled"))
                        .font(.system(size: 11))
                        .foregroundStyle(labelColor)
                }
            } else if !appState.hasEnabledSubscriptionSources {
                Text(L10n.t("settings.sub.no_enabled_sources"))
                    .font(.system(size: 11))
                    .foregroundStyle(labelColor)
            } else {
                let reasonText: String = {
                    if case .failed(let msg) = appState.subscriptionQuotaState {
                        return L10n.f("settings.sub.query_failed_detail", msg)
                    }
                    if case .unavailable(let reason) = appState.subscriptionQuotaState {
                        return reason
                    }
                    return L10n.t("settings.sub.no_quota_yet")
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
            Text(tokens.isHardware ? "SESSION TRAFFIC" : L10n.t("settings.sub.session_preview_title"))
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(labelColor)

            VStack(spacing: 5) {
                HStack {
                    Text(L10n.t("panel.session_traffic"))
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
                        .overlay(
                            HardwareDisplaySheenOverlay(isDark: tokens.isDark)
                                .clipShape(shape)
                        )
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

    private func keychainStatusBadge(stored: Bool, storedLabel: String? = nil, tokens: PanelThemeTokens) -> some View {
        let label = stored ? (storedLabel ?? L10n.t("settings.badge.stored")) : L10n.t("settings.badge.not_set")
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
                label = L10n.t("settings.daemon.badge.running")
                color = tokens.goodAccent
            } else {
                label = L10n.t("settings.daemon.badge.stopped")
                color = tokens.warnAccent
            }
        } else {
            label = L10n.t("settings.daemon.badge.not_installed")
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
        panel.message = L10n.t("settings.picker.config_message")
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
        panel.message = L10n.t("settings.picker.icloud_message")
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
