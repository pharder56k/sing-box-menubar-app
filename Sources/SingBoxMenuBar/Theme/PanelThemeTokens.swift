import AppKit
import SingBoxCore
import SwiftUI

/// Immutable design-token snapshot resolved for one `(PanelTheme, ColorScheme)` pair.
/// Covers all 6 palettes (3 switchable themes × Light/Dark) so Stage 3 (panel) and Stage 4
/// (unified Bento Settings) can share one exact source of visual truth.
struct PanelThemeTokens: Sendable {
    let theme: PanelTheme
    let colorScheme: ColorScheme

    // MARK: - Geometry & Chrome
    let panelCornerRadius: CGFloat
    let cardCornerRadius: CGFloat
    let controlCornerRadius: CGFloat

    // MARK: - Panel & Settings Surfaces
    let panelBackground: Color
    let panelGradientTop: Color
    let panelGradientBottom: Color
    let settingsBackground: Color
    let settingsWindowNSBackground: NSColor
    let topChromeBackground: Color
    let footerBackground: Color

    // MARK: - Cards, Wells & Segmented Controls
    let cardBackground: Color
    let cardHoverBackground: Color
    let cardBorder: Color
    let cardSpecularTop: Color
    let activeSegmentBackground: Color
    let segmentWellBackground: Color
    let recessedWell: Color
    let chassisBorder: Color
    let keycapTop: Color
    let keycapBottom: Color

    // MARK: - Borders & Hairlines
    let rimTop: Color
    let rimBottom: Color
    let hairline: Color

    // MARK: - Hardware Display Screen (Reflective Silver-Sage LCD in Light / Obsidian OLED in Dark)
    let displayGradientTop: Color
    let displayGradientMid: Color
    let displayGradientBottom: Color
    let displayBorder: Color
    let displayPrimaryText: Color
    let displayMutedText: Color
    let displayUnlitCell: Color

    // MARK: - Semantic Telemetry & Accent Colors
    let downloadAccent: Color
    let uploadAccent: Color
    let memoryAccent: Color
    let goodAccent: Color
    let warnAccent: Color
    let dangerAccent: Color
    let hardwareOrange: Color

    // MARK: - Typography
    let primaryText: Color
    let secondaryText: Color
    let tertiaryText: Color

    // MARK: - Floating Toast Pill
    let toastBackground: Color
    let toastForeground: Color
    let toastBorder: Color

    var isDark: Bool {
        colorScheme == .dark
    }

    var isHardware: Bool {
        theme == .tactileHardware
    }

    var isLiquid: Bool {
        theme == .liquidKinetic
    }

    /// Primary interactive accent for the active theme (Cyan in Liquid, Teal/Emerald in Classic, Signal Orange in Hardware).
    var primaryAccent: Color {
        switch theme {
        case .classic: return downloadAccent
        case .liquidKinetic: return downloadAccent
        case .tactileHardware: return hardwareOrange
        }
    }

    /// Semantic status dot color for a stopped/disconnected state.
    var stoppedAccent: Color {
        isDark ? Color(hex: 0x64748B) : Color(hex: 0x94A3B8)
    }

    /// Linear gradient for the panel outer container (anodized aluminum in Hardware, subtle flat/glass wash elsewhere).
    var panelSurfaceGradient: LinearGradient {
        LinearGradient(
            colors: [panelGradientTop, panelGradientBottom],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Linear gradient for the panel specular rim stroke.
    var rimGradient: LinearGradient {
        LinearGradient(
            colors: [rimTop, rimBottom],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Linear gradient for the recessed hardware display (Reflective Silver-Sage LCD in Light / Obsidian OLED in Dark).
    var displaySurfaceGradient: LinearGradient {
        LinearGradient(
            colors: [displayGradientTop, displayGradientMid, displayGradientBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Semantic Latency & Quota Helpers

    /// Calibrated HTTP/TLS URLTest latency color for normal panel/settings cards.
    func latencyColor(for delay: Int32) -> Color {
        switch LatencyRating.tier(for: delay) {
        case .good:
            return goodAccent
        case .normal:
            return warnAccent
        case .slow:
            return dangerAccent
        }
    }

    /// Hardware display-screen (Reflective LCD / Obsidian OLED) calibrated latency color.
    func displayLatencyColor(for delay: Int32) -> Color {
        guard theme == .tactileHardware else {
            return latencyColor(for: delay)
        }
        switch LatencyRating.tier(for: delay) {
        case .good:
            return isDark ? Color(hex: 0x2DD4BF) : Color(hex: 0x0F766E)
        case .normal:
            return isDark ? Color(hex: 0xFBBF24) : Color(hex: 0xB45309)
        case .slow:
            return isDark ? Color(hex: 0xFB7185) : Color(hex: 0xB91C1C)
        }
    }

    /// Traffic quota fill color based on used ratio `[0, 1]`.
    func quotaColor(for ratio: Double) -> Color {
        let clamped = min(max(ratio, 0.0), 1.0)
        if clamped >= 0.90 {
            return dangerAccent
        }
        if clamped >= 0.72 {
            return warnAccent
        }
        return downloadAccent
    }

    /// Hardware display-screen (Reflective LCD / Obsidian OLED) quota gauge color.
    func displayQuotaColor(for ratio: Double) -> Color {
        guard theme == .tactileHardware else {
            return quotaColor(for: ratio)
        }
        let clamped = min(max(ratio, 0.0), 1.0)
        if clamped >= 0.90 {
            return isDark ? Color(hex: 0xFB7185) : Color(hex: 0xB91C1C)
        }
        if clamped >= 0.72 {
            return hardwareOrange
        }
        return downloadAccent
    }

    /// Convenience helper for `SettingsWindowController` to blend its transparent titlebar with the active theme body.
    static func settingsWindowBackgroundColor(theme: PanelTheme, colorScheme: ColorScheme) -> NSColor {
        resolve(theme: theme, colorScheme: colorScheme).settingsWindowNSBackground
    }

    // MARK: - 6-Palette Resolver (3 Themes × Light/Dark)

    static func resolve(theme: PanelTheme, colorScheme: ColorScheme) -> PanelThemeTokens {
        switch (theme, colorScheme) {
        case (.classic, .dark):
            return classicDark
        case (.classic, .light):
            return classicLight
        case (.liquidKinetic, .dark):
            return liquidKineticDark
        case (.liquidKinetic, .light):
            return liquidKineticLight
        case (.tactileHardware, .dark):
            return tactileHardwareDark
        case (.tactileHardware, .light):
            return tactileHardwareLight
        @unknown default:
            return resolve(theme: theme, colorScheme: .dark)
        }
    }

    // MARK: - 1. Classic (经典精密仪表盘 · 精修版)

    private static let classicDark = PanelThemeTokens(
        theme: .classic,
        colorScheme: .dark,
        panelCornerRadius: 16,
        cardCornerRadius: 10,
        controlCornerRadius: 6,
        panelBackground: Color(hex: 0x111928, opacity: 0.93),
        panelGradientTop: Color(hex: 0x111928, opacity: 0.93),
        panelGradientBottom: Color(hex: 0x0E1522, opacity: 0.95),
        settingsBackground: Color(hex: 0x111928),
        settingsWindowNSBackground: NSColor(hex: 0x111928, alpha: 1.0),
        topChromeBackground: Color(hex: 0x0D1421),
        footerBackground: Color(hex: 0x0A101C, opacity: 0.50),
        cardBackground: Color(hex: 0x182338),
        cardHoverBackground: Color(hex: 0x1E2C46),
        cardBorder: Color(hex: 0x94B8E8, opacity: 0.14),
        cardSpecularTop: Color(hex: 0x94C5FF, opacity: 0.18),
        activeSegmentBackground: Color(hex: 0x253653),
        segmentWellBackground: Color(hex: 0x0B1220, opacity: 0.72),
        recessedWell: Color(hex: 0x0B1220),
        chassisBorder: Color(hex: 0x94B8E8, opacity: 0.16),
        keycapTop: Color(hex: 0x253653),
        keycapBottom: Color(hex: 0x1D2B44),
        rimTop: Color(hex: 0x94C5FF, opacity: 0.22),
        rimBottom: Color(hex: 0x94C5FF, opacity: 0.08),
        hairline: Color(hex: 0x94B8E8, opacity: 0.11),
        displayGradientTop: Color(hex: 0x0D1421),
        displayGradientMid: Color(hex: 0x0F1726),
        displayGradientBottom: Color(hex: 0x0B111C),
        displayBorder: Color(hex: 0x94B8E8, opacity: 0.14),
        displayPrimaryText: Color(hex: 0xF1F5F9),
        displayMutedText: Color(hex: 0x93A8C4),
        displayUnlitCell: Color(hex: 0x94B8E8, opacity: 0.12),
        downloadAccent: Color(hex: 0x2DD4BF),
        uploadAccent: Color(hex: 0x818CF8),
        memoryAccent: Color(hex: 0x38BDF8),
        goodAccent: Color(hex: 0x2DD4BF),
        warnAccent: Color(hex: 0xFCD34D),
        dangerAccent: Color(hex: 0xFDA4AF),
        hardwareOrange: Color(hex: 0xFB923C),
        primaryText: Color(hex: 0xF1F5F9),
        secondaryText: Color(hex: 0x93A8C4),
        tertiaryText: Color(hex: 0x93A8C4, opacity: 0.70),
        toastBackground: Color(hex: 0x132036, opacity: 0.96),
        toastForeground: Color(hex: 0xF1F5F9),
        toastBorder: Color(hex: 0x94C5FF, opacity: 0.24)
    )

    private static let classicLight = PanelThemeTokens(
        theme: .classic,
        colorScheme: .light,
        panelCornerRadius: 16,
        cardCornerRadius: 10,
        controlCornerRadius: 6,
        panelBackground: Color(hex: 0xFCFDFD, opacity: 0.86),
        panelGradientTop: Color(hex: 0xFCFDFD, opacity: 0.88),
        panelGradientBottom: Color(hex: 0xF5F8FB, opacity: 0.86),
        settingsBackground: Color(hex: 0xF4F6F9),
        settingsWindowNSBackground: NSColor(hex: 0xF4F6F9, alpha: 1.0),
        topChromeBackground: Color(hex: 0xFFFFFF),
        footerBackground: Color(hex: 0xF4F6F9, opacity: 0.72),
        cardBackground: Color(hex: 0xFFFFFF),
        cardHoverBackground: Color(hex: 0xF4F7FB),
        cardBorder: Color(hex: 0x0F172A, opacity: 0.08),
        cardSpecularTop: Color(hex: 0xFFFFFF, opacity: 0.95),
        activeSegmentBackground: Color(hex: 0xFFFFFF),
        segmentWellBackground: Color(hex: 0x0F172A, opacity: 0.055),
        recessedWell: Color(hex: 0xEBF0F5),
        chassisBorder: Color(hex: 0x0F172A, opacity: 0.10),
        keycapTop: Color(hex: 0xFFFFFF),
        keycapBottom: Color(hex: 0xF4F6F9),
        rimTop: Color(hex: 0x0F172A, opacity: 0.09),
        rimBottom: Color(hex: 0x0F172A, opacity: 0.13),
        hairline: Color(hex: 0x0F172A, opacity: 0.09),
        displayGradientTop: Color(hex: 0xF8FAFC),
        displayGradientMid: Color(hex: 0xF4F6F9),
        displayGradientBottom: Color(hex: 0xEEF2F7),
        displayBorder: Color(hex: 0x0F172A, opacity: 0.09),
        displayPrimaryText: Color(hex: 0x0F172A),
        displayMutedText: Color(hex: 0x53647A),
        displayUnlitCell: Color(hex: 0x0F172A, opacity: 0.08),
        downloadAccent: Color(hex: 0x0FA968),
        uploadAccent: Color(hex: 0x6366F1),
        memoryAccent: Color(hex: 0x0EA5E9),
        goodAccent: Color(hex: 0x0FA968),
        warnAccent: Color(hex: 0xD97706),
        dangerAccent: Color(hex: 0xDC2626),
        hardwareOrange: Color(hex: 0xEA580C),
        primaryText: Color(hex: 0x0F172A),
        secondaryText: Color(hex: 0x53647A),
        tertiaryText: Color(hex: 0x53647A, opacity: 0.68),
        toastBackground: Color(hex: 0x0F172A, opacity: 0.92),
        toastForeground: Color(hex: 0xF8FAFC),
        toastBorder: Color(hex: 0xFFFFFF, opacity: 0.14)
    )

    // MARK: - 2. Liquid Kinetic (液态流光台)

    private static let liquidKineticDark = PanelThemeTokens(
        theme: .liquidKinetic,
        colorScheme: .dark,
        panelCornerRadius: 20,
        cardCornerRadius: 13,
        controlCornerRadius: 8,
        panelBackground: Color(hex: 0x0E1422, opacity: 0.78),
        panelGradientTop: Color(hex: 0x11192B, opacity: 0.80),
        panelGradientBottom: Color(hex: 0x0B101C, opacity: 0.82),
        settingsBackground: Color(hex: 0x0D1320),
        settingsWindowNSBackground: NSColor(hex: 0x0D1320, alpha: 1.0),
        topChromeBackground: Color(hex: 0x090E1A, opacity: 0.70),
        footerBackground: Color(hex: 0x090E1A, opacity: 0.60),
        cardBackground: Color.white.opacity(0.055),
        cardHoverBackground: Color.white.opacity(0.095),
        cardBorder: Color.white.opacity(0.10),
        cardSpecularTop: Color.white.opacity(0.18),
        activeSegmentBackground: Color.white.opacity(0.15),
        segmentWellBackground: Color.white.opacity(0.06),
        recessedWell: Color(hex: 0x080C16, opacity: 0.72),
        chassisBorder: Color.white.opacity(0.14),
        keycapTop: Color.white.opacity(0.16),
        keycapBottom: Color.white.opacity(0.08),
        rimTop: Color.white.opacity(0.24),
        rimBottom: Color.white.opacity(0.07),
        hairline: Color.white.opacity(0.10),
        displayGradientTop: Color(hex: 0x0A101E, opacity: 0.82),
        displayGradientMid: Color(hex: 0x0D1526, opacity: 0.78),
        displayGradientBottom: Color(hex: 0x090E1A, opacity: 0.86),
        displayBorder: Color.white.opacity(0.12),
        displayPrimaryText: Color(hex: 0xF4F7FB),
        displayMutedText: Color(hex: 0x98A6BC),
        displayUnlitCell: Color.white.opacity(0.09),
        downloadAccent: Color(hex: 0x22D3EE),
        uploadAccent: Color(hex: 0xA78BFA),
        memoryAccent: Color(hex: 0x34D399),
        goodAccent: Color(hex: 0x34D399),
        warnAccent: Color(hex: 0xFBBF24),
        dangerAccent: Color(hex: 0xFB7185),
        hardwareOrange: Color(hex: 0xFB923C),
        primaryText: Color(hex: 0xF4F7FB),
        secondaryText: Color(hex: 0x98A6BC),
        tertiaryText: Color(hex: 0x98A6BC, opacity: 0.68),
        toastBackground: Color(hex: 0x0F1726, opacity: 0.95),
        toastForeground: Color(hex: 0xF4F7FB),
        toastBorder: Color.white.opacity(0.18)
    )

    private static let liquidKineticLight = PanelThemeTokens(
        theme: .liquidKinetic,
        colorScheme: .light,
        panelCornerRadius: 20,
        cardCornerRadius: 13,
        controlCornerRadius: 8,
        panelBackground: Color(hex: 0xF8FBFF, opacity: 0.76),
        panelGradientTop: Color(hex: 0xFAFDFE, opacity: 0.82),
        panelGradientBottom: Color(hex: 0xF1F6FD, opacity: 0.76),
        settingsBackground: Color(hex: 0xEDF3FA),
        settingsWindowNSBackground: NSColor(hex: 0xEDF3FA, alpha: 1.0),
        topChromeBackground: Color(hex: 0xF2F7FE, opacity: 0.80),
        footerBackground: Color(hex: 0xEEF4FC, opacity: 0.68),
        cardBackground: Color.white.opacity(0.68),
        cardHoverBackground: Color.white.opacity(0.86),
        cardBorder: Color(hex: 0x0F172A, opacity: 0.08),
        cardSpecularTop: Color.white.opacity(0.96),
        activeSegmentBackground: Color(hex: 0xFFFFFF),
        segmentWellBackground: Color(hex: 0x0F172A, opacity: 0.055),
        recessedWell: Color(hex: 0xE2ECF8, opacity: 0.72),
        chassisBorder: Color(hex: 0x0F172A, opacity: 0.10),
        keycapTop: Color(hex: 0xFFFFFF),
        keycapBottom: Color(hex: 0xF3F7FD),
        rimTop: Color.white.opacity(0.92),
        rimBottom: Color(hex: 0x0F172A, opacity: 0.11),
        hairline: Color(hex: 0x0F172A, opacity: 0.08),
        displayGradientTop: Color.white.opacity(0.76),
        displayGradientMid: Color(hex: 0xF5F9FF, opacity: 0.72),
        displayGradientBottom: Color(hex: 0xECF3FC, opacity: 0.80),
        displayBorder: Color(hex: 0x0F172A, opacity: 0.09),
        displayPrimaryText: Color(hex: 0x0F172A),
        displayMutedText: Color(hex: 0x516075),
        displayUnlitCell: Color(hex: 0x0F172A, opacity: 0.08),
        downloadAccent: Color(hex: 0x0891B2),
        uploadAccent: Color(hex: 0x6366F1),
        memoryAccent: Color(hex: 0x059669),
        goodAccent: Color(hex: 0x059669),
        warnAccent: Color(hex: 0xD97706),
        dangerAccent: Color(hex: 0xE11D48),
        hardwareOrange: Color(hex: 0xEA580C),
        primaryText: Color(hex: 0x0F172A),
        secondaryText: Color(hex: 0x516075),
        tertiaryText: Color(hex: 0x516075, opacity: 0.66),
        toastBackground: Color(hex: 0x0F1726, opacity: 0.94),
        toastForeground: Color(hex: 0xF4F7FB),
        toastBorder: Color.white.opacity(0.18)
    )

    // MARK: - 3. Tactile Hardware (精密信号硬件台)

    /// Light Mode: Anodized silver-warm aluminum + Reflective Silver-Sage LCD (ZERO black hole!).
    private static let tactileHardwareLight = PanelThemeTokens(
        theme: .tactileHardware,
        colorScheme: .light,
        panelCornerRadius: 16,
        cardCornerRadius: 10,
        controlCornerRadius: 6,
        panelBackground: Color(hex: 0xF1EFE8),
        panelGradientTop: Color(hex: 0xF6F4EE),
        panelGradientBottom: Color(hex: 0xECE9E1),
        settingsBackground: Color(hex: 0xEFECE4),
        settingsWindowNSBackground: NSColor(hex: 0xEFECE4, alpha: 1.0),
        topChromeBackground: Color(hex: 0xF4F2EC),
        footerBackground: Color(hex: 0xE7E4DB, opacity: 0.92),
        cardBackground: Color(hex: 0xF8F6F1),
        cardHoverBackground: Color(hex: 0xFDFCFA),
        cardBorder: Color(hex: 0xC9C5BB),
        cardSpecularTop: Color.white.opacity(0.82),
        activeSegmentBackground: Color(hex: 0xFFFFFF),
        segmentWellBackground: Color(hex: 0xE1DED5),
        recessedWell: Color(hex: 0xE1DED5),
        chassisBorder: Color(hex: 0xC9C5BB),
        keycapTop: Color(hex: 0xFFFFFF),
        keycapBottom: Color(hex: 0xF6F4EE),
        rimTop: Color.white.opacity(0.85),
        rimBottom: Color(hex: 0xB8B3A8, opacity: 0.70),
        hairline: Color(hex: 0xC9C5BB, opacity: 0.72),
        displayGradientTop: Color(hex: 0xDDE0D8),
        displayGradientMid: Color(hex: 0xE4E6DF),
        displayGradientBottom: Color(hex: 0xDADCD4),
        displayBorder: Color(hex: 0xBFBBB0),
        displayPrimaryText: Color(hex: 0x15171A),
        displayMutedText: Color(hex: 0x5F656D),
        displayUnlitCell: Color(hex: 0x18181B, opacity: 0.10),
        downloadAccent: Color(hex: 0x0D9488),
        uploadAccent: Color(hex: 0x2563EB),
        memoryAccent: Color(hex: 0x059669),
        goodAccent: Color(hex: 0x0D9488),
        warnAccent: Color(hex: 0xD97706),
        dangerAccent: Color(hex: 0xDC2626),
        hardwareOrange: Color(hex: 0xEA580C),
        primaryText: Color(hex: 0x181A1F),
        secondaryText: Color(hex: 0x5A606A),
        tertiaryText: Color(hex: 0x5A606A, opacity: 0.72),
        toastBackground: Color(hex: 0x1C1E24, opacity: 0.96),
        toastForeground: Color(hex: 0xF4F5F7),
        toastBorder: Color(hex: 0x3A3E47)
    )

    /// Dark Mode: Matte carbon aluminum + Obsidian OLED display.
    private static let tactileHardwareDark = PanelThemeTokens(
        theme: .tactileHardware,
        colorScheme: .dark,
        panelCornerRadius: 16,
        cardCornerRadius: 10,
        controlCornerRadius: 6,
        panelBackground: Color(hex: 0x1B1D22),
        panelGradientTop: Color(hex: 0x1F2126),
        panelGradientBottom: Color(hex: 0x17181C),
        settingsBackground: Color(hex: 0x18191D),
        settingsWindowNSBackground: NSColor(hex: 0x18191D, alpha: 1.0),
        topChromeBackground: Color(hex: 0x1D1F24),
        footerBackground: Color(hex: 0x121317, opacity: 0.96),
        cardBackground: Color(hex: 0x1C1E24),
        cardHoverBackground: Color(hex: 0x242730),
        cardBorder: Color(hex: 0x32353D),
        cardSpecularTop: Color.white.opacity(0.08),
        activeSegmentBackground: Color(hex: 0x32363E),
        segmentWellBackground: Color(hex: 0x101114),
        recessedWell: Color(hex: 0x101114),
        chassisBorder: Color(hex: 0x32353D),
        keycapTop: Color(hex: 0x32363E),
        keycapBottom: Color(hex: 0x262930),
        rimTop: Color.white.opacity(0.11),
        rimBottom: Color(hex: 0x0A0B0D, opacity: 0.80),
        hairline: Color(hex: 0x32353D, opacity: 0.75),
        displayGradientTop: Color(hex: 0x08090B),
        displayGradientMid: Color(hex: 0x08090B),
        displayGradientBottom: Color(hex: 0x08090B),
        displayBorder: Color(hex: 0x262930),
        displayPrimaryText: Color(hex: 0xEEF2F6),
        displayMutedText: Color(hex: 0x8B93A0),
        displayUnlitCell: Color.white.opacity(0.09),
        downloadAccent: Color(hex: 0x2DD4BF),
        uploadAccent: Color(hex: 0x38BDF8),
        memoryAccent: Color(hex: 0x34D399),
        goodAccent: Color(hex: 0x2DD4BF),
        warnAccent: Color(hex: 0xFBBF24),
        dangerAccent: Color(hex: 0xFB7185),
        hardwareOrange: Color(hex: 0xFF6B2B),
        primaryText: Color(hex: 0xEEF2F6),
        secondaryText: Color(hex: 0x949CA8),
        tertiaryText: Color(hex: 0x949CA8, opacity: 0.68),
        toastBackground: Color(hex: 0x0B0C0F, opacity: 0.96),
        toastForeground: Color(hex: 0xEEF2F6),
        toastBorder: Color(hex: 0x32353D)
    )
}

// MARK: - Exact Hex Color Initializers

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}
