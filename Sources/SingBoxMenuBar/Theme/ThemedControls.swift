import Combine
import CoreGraphics
import SingBoxCore
import SwiftUI

@MainActor
private final class ControlHoverState: ObservableObject {
    @Published var isHovered: Bool = false
}

@MainActor
private final class SegmentInteractionState: ObservableObject {
    @Published var hoveredIndex: Int?
}

// MARK: - 1. Themed Surface Card

/// Reusable surface container that adapts automatically across all 3 themes:
/// - `.liquidKinetic`: Frosted Bento chamber with top inner specular edge highlight
/// - `.classic`: Crisp slate/white instrument card with hairline rim
/// - `.tactileHardware`: Anodized aluminum / carbon hardware module with machined bevel
struct ThemedSurfaceCard<Content: View>: View {
    let tokens: PanelThemeTokens
    var cornerRadius: CGFloat? = nil
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 10
    var isHovered: Bool = false
    @ViewBuilder let content: () -> Content

    private var resolvedCornerRadius: CGFloat {
        cornerRadius ?? tokens.cardCornerRadius
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)

        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                switch tokens.theme {
                case .liquidKinetic:
                    shape
                        .fill(isHovered ? tokens.cardHoverBackground : tokens.cardBackground)
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [tokens.cardSpecularTop, tokens.cardBorder],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: tokens.isDark ? 0.85 : 1.0
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(tokens.isDark ? 0.22 : 0.055),
                            radius: tokens.isDark ? 8 : 6,
                            x: 0,
                            y: tokens.isDark ? 3 : 2
                        )

                case .classic:
                    shape
                        .fill(isHovered ? tokens.cardHoverBackground : tokens.cardBackground)
                        .overlay(
                            shape.strokeBorder(tokens.cardBorder, lineWidth: 0.6)
                        )
                        .shadow(
                            color: Color.black.opacity(tokens.isDark ? 0.16 : 0.04),
                            radius: tokens.isDark ? 4 : 3,
                            x: 0,
                            y: 1
                        )

                case .tactileHardware:
                    shape
                        .fill(isHovered ? tokens.cardHoverBackground : tokens.cardBackground)
                        .overlay(
                            shape.strokeBorder(tokens.chassisBorder, lineWidth: 1.0)
                        )
                        .overlay(
                            // Machined top inner bevel highlight
                            shape
                                .inset(by: 1.0)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [tokens.cardSpecularTop, Color.clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                        .shadow(
                            color: Color.black.opacity(tokens.isDark ? 0.30 : 0.06),
                            radius: 2,
                            x: 0,
                            y: 1
                        )
                }
            }
    }
}

// MARK: - 2. Themed Segmented Control

struct ThemedSegmentItem<Option: Hashable>: Identifiable {
    let option: Option
    let title: String
    let monospaceSuffix: String?

    var id: Option { option }

    init(option: Option, title: String, monospaceSuffix: String? = nil) {
        self.option = option
        self.title = title
        self.monospaceSuffix = monospaceSuffix
    }
}

/// Multi-option segmented selector:
/// - `.classic` & `.liquidKinetic`: Smooth spring-animated sliding pill (`@Namespace` + `.matchedGeometryEffect`)
/// - `.tactileHardware`: Recessed well with backlit tactile keycaps & illuminated Signal Orange status LED dot
struct ThemedSegmentedControl<Option: Hashable>: View {
    let items: [ThemedSegmentItem<Option>]
    let selected: Option
    let tokens: PanelThemeTokens
    var isDisabled: Bool = false
    var height: CGFloat = 26
    let onSelect: (Option) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNamespace
    @StateObject private var interaction = SegmentInteractionState()

    init(
        items: [ThemedSegmentItem<Option>],
        selected: Option,
        tokens: PanelThemeTokens,
        isDisabled: Bool = false,
        height: CGFloat = 26,
        onSelect: @escaping (Option) -> Void
    ) {
        self.items = items
        self.selected = selected
        self.tokens = tokens
        self.isDisabled = isDisabled
        self.height = height
        self.onSelect = onSelect
    }

    init(
        options: [Option],
        selected: Option,
        tokens: PanelThemeTokens,
        isDisabled: Bool = false,
        height: CGFloat = 26,
        title: (Option) -> String,
        monospaceSuffix: ((Option) -> String?)? = nil,
        onSelect: @escaping (Option) -> Void
    ) {
        self.items = options.map { option in
            ThemedSegmentItem(
                option: option,
                title: title(option),
                monospaceSuffix: monospaceSuffix?(option)
            )
        }
        self.selected = selected
        self.tokens = tokens
        self.isDisabled = isDisabled
        self.height = height
        self.onSelect = onSelect
    }

    var body: some View {
        let wellRadius = tokens.isLiquid ? 9.0 : (tokens.isHardware ? 7.0 : 7.0)
        let wellShape = RoundedRectangle(cornerRadius: wellRadius, style: .continuous)

        HStack(spacing: tokens.isHardware ? 3 : 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                segmentButton(for: item, index: index)
            }
        }
        .padding(tokens.isHardware ? 3 : 2)
        .frame(height: height)
        .background(tokens.segmentWellBackground, in: wellShape)
        .overlay(
            wellShape.strokeBorder(
                tokens.isHardware ? tokens.chassisBorder : tokens.hairline,
                lineWidth: tokens.isHardware ? 0.9 : 0.5
            )
        )
        .opacity(isDisabled ? 0.55 : 1.0)
    }

    @ViewBuilder
    private func segmentButton(for item: ThemedSegmentItem<Option>, index: Int) -> some View {
        let isSelected = item.option == selected
        let isHovered = interaction.hoveredIndex == index && !isDisabled
        let itemRadius = tokens.isLiquid ? 7.0 : 5.0
        let itemShape = RoundedRectangle(cornerRadius: itemRadius, style: .continuous)

        Button {
            guard !isDisabled, item.option != selected else { return }
            if reduceMotion {
                onSelect(item.option)
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                    onSelect(item.option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if tokens.isHardware {
                    Circle()
                        .fill(isSelected ? tokens.hardwareOrange : tokens.displayUnlitCell)
                        .frame(width: 4.5, height: 4.5)
                        .shadow(
                            color: isSelected ? tokens.hardwareOrange.opacity(tokens.isDark ? 0.85 : 0.55) : .clear,
                            radius: isSelected ? 3 : 0
                        )
                }

                Text(item.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tokens.primaryText : tokens.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if let suffix = item.monospaceSuffix, !suffix.isEmpty {
                    Text(suffix)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? tokens.secondaryText : tokens.tertiaryText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 6)
            .background {
                if tokens.isHardware {
                    hardwareKeycapBackground(shape: itemShape, isSelected: isSelected, isHovered: isHovered)
                } else {
                    slidingPillBackground(shape: itemShape, isSelected: isSelected, isHovered: isHovered)
                }
            }
            .contentShape(itemShape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isDisabled)
        .onHover { over in
            interaction.hoveredIndex = over ? index : (interaction.hoveredIndex == index ? nil : interaction.hoveredIndex)
        }
    }

    @ViewBuilder
    private func slidingPillBackground(
        shape: RoundedRectangle,
        isSelected: Bool,
        isHovered: Bool
    ) -> some View {
        ZStack {
            if isSelected {
                shape
                    .fill(tokens.activeSegmentBackground)
                    .overlay(
                        shape.strokeBorder(
                            tokens.isLiquid ? tokens.cardSpecularTop : tokens.cardBorder,
                            lineWidth: tokens.isLiquid ? 0.75 : 0.5
                        )
                    )
                    .shadow(
                        color: Color.black.opacity(tokens.isDark ? 0.24 : 0.08),
                        radius: tokens.isLiquid ? 4 : 2,
                        x: 0,
                        y: 1
                    )
                    .matchedGeometryEffect(id: "activeSegmentPill", in: pillNamespace)
            } else if isHovered {
                shape.fill(tokens.primaryText.opacity(tokens.isDark ? 0.06 : 0.04))
            }
        }
    }

    @ViewBuilder
    private func hardwareKeycapBackground(
        shape: RoundedRectangle,
        isSelected: Bool,
        isHovered: Bool
    ) -> some View {
        let topColor = isSelected
            ? tokens.keycapTop
            : (isHovered ? tokens.cardHoverBackground : tokens.cardBackground.opacity(0.75))
        let bottomColor = isSelected
            ? tokens.keycapBottom
            : tokens.cardBackground.opacity(0.65)

        shape
            .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
            .overlay(
                shape.strokeBorder(
                    isSelected ? tokens.chassisBorder : tokens.chassisBorder.opacity(0.55),
                    lineWidth: isSelected ? 0.85 : 0.5
                )
            )
            .shadow(
                color: Color.black.opacity(isSelected ? (tokens.isDark ? 0.35 : 0.12) : 0.03),
                radius: isSelected ? 1.5 : 0.5,
                x: 0,
                y: isSelected ? 1 : 0.5
            )
    }
}

// MARK: - 3. Status Beacon Dot & Themed Power Control

/// Live status indicator dot with concentric sonar pulse.
/// 0% Idle Energy Rule: `TimelineView` pauses whenever `!isActive || !isVisible || accessibilityReduceMotion`.
struct StatusBeaconDot: View {
    let color: Color
    let isActive: Bool
    var size: CGFloat = 7
    var isVisible: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shouldAnimate: Bool {
        isActive && isVisible && !reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { context in
            let progress: Double = shouldAnimate
                ? (context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2)
                : 0.0

            ZStack {
                if shouldAnimate {
                    Circle()
                        .stroke(color.opacity((1.0 - progress) * 0.55), lineWidth: 1.2)
                        .frame(width: size * (1.0 + progress * 1.9), height: size * (1.0 + progress * 1.9))
                }

                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .shadow(color: isActive ? color.opacity(0.55) : .clear, radius: isActive ? 3 : 0)
            }
            .frame(width: size * 2.6, height: size * 2.6)
        }
    }
}

/// Theme-aware primary power switch:
/// - `.classic`: Compact native-feel pill toggle switch with status glow
/// - `.liquidKinetic`: 34×34 squircle luminous orbital power button with breathing halo (`TimelineView` paused when idle)
/// - `.tactileHardware`: Physical `OFF | ON` rocker switch in a recessed well with snapping emerald thumb
struct ThemedPowerControl: View {
    let isRunning: Bool
    var isBusy: Bool = false
    var isVisible: Bool = true
    let tokens: PanelThemeTokens
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = ControlHoverState()

    private var shouldPulseOrbital: Bool {
        tokens.isLiquid && isRunning && isVisible && !reduceMotion
    }

    var body: some View {
        Button {
            guard !isBusy else { return }
            action()
        } label: {
            switch tokens.theme {
            case .classic:
                classicPillSwitch
            case .liquidKinetic:
                liquidOrbitalButton
            case .tactileHardware:
                hardwareRockerSwitch
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isBusy)
        .onHover { hoverState.isHovered = $0 }
        .opacity(isBusy ? 0.72 : 1.0)
        .accessibilityLabel(isRunning ? L10n.t("panel.power.stop") : L10n.t("panel.power.start"))
    }

    // Classic: Compact native-feel pill toggle switch
    private var classicPillSwitch: some View {
        let trackWidth: CGFloat = 38
        let trackHeight: CGFloat = 21
        let thumbSize: CGFloat = 15

        return ZStack(alignment: isRunning ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isRunning ? tokens.downloadAccent : tokens.segmentWellBackground)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isRunning ? tokens.downloadAccent.opacity(0.45) : tokens.cardBorder,
                            lineWidth: 0.75
                        )
                )
                .shadow(
                    color: isRunning ? tokens.downloadAccent.opacity(tokens.isDark ? 0.35 : 0.22) : .clear,
                    radius: hoverState.isHovered ? 5 : 3
                )

            Circle()
                .fill(Color.white)
                .frame(width: thumbSize, height: thumbSize)
                .shadow(color: Color.black.opacity(0.24), radius: 1.5, x: 0, y: 1)
                .padding(.horizontal, 3)
        }
        .frame(width: trackWidth, height: trackHeight)
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.78), value: isRunning)
    }

    // Liquid Kinetic: 34×34 squircle luminous orbital power button with breathing concentric halo
    private var liquidOrbitalButton: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldPulseOrbital)) { context in
            let wave: Double = shouldPulseOrbital
                ? (sin(context.date.timeIntervalSinceReferenceDate * 2.6) * 0.5 + 0.5)
                : 0.0
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

            ZStack {
                if isRunning {
                    // Breathing concentric orbital halo
                    shape
                        .stroke(
                            LinearGradient(
                                colors: [tokens.downloadAccent, tokens.uploadAccent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.4
                        )
                        .frame(width: 34 + CGFloat(wave * 5.0), height: 34 + CGFloat(wave * 5.0))
                        .opacity(shouldPulseOrbital ? (0.48 - wave * 0.34) : 0.28)
                }

                shape
                    .fill(
                        isRunning
                            ? LinearGradient(
                                colors: [
                                    tokens.downloadAccent.opacity(tokens.isDark ? 0.28 : 0.20),
                                    tokens.uploadAccent.opacity(tokens.isDark ? 0.20 : 0.14)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            : LinearGradient(
                                colors: [
                                    tokens.cardBackground,
                                    tokens.cardBackground
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .overlay(
                        shape.strokeBorder(
                            isRunning
                                ? LinearGradient(
                                    colors: [tokens.downloadAccent.opacity(0.85), tokens.uploadAccent.opacity(0.45)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                : LinearGradient(
                                    colors: [tokens.cardSpecularTop, tokens.cardBorder],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                            lineWidth: isRunning ? 1.1 : 0.8
                        )
                    )
                    .shadow(
                        color: isRunning ? tokens.downloadAccent.opacity(0.32 + wave * 0.18) : .clear,
                        radius: hoverState.isHovered ? 9 : 6
                    )
                    .frame(width: 34, height: 34)

                Image(systemName: isBusy ? "arrow.triangle.2.circlepath" : "power")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isRunning ? tokens.downloadAccent : tokens.secondaryText)
            }
            .frame(width: 38, height: 38)
            .scaleEffect(hoverState.isHovered ? 1.03 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoverState.isHovered)
        }
    }

    // Tactile Hardware: Physical OFF | ON rocker switch in a recessed well with snapping emerald thumb
    private var hardwareRockerSwitch: some View {
        let wellShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 5, style: .continuous)

        return ZStack {
            wellShape
                .fill(tokens.recessedWell)
                .overlay(wellShape.strokeBorder(tokens.chassisBorder, lineWidth: 1.0))

            HStack(spacing: 0) {
                Text("OFF")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(isRunning ? tokens.tertiaryText : tokens.primaryText)
                    .frame(maxWidth: .infinity)

                Text("ON")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(isRunning ? tokens.goodAccent : tokens.tertiaryText)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 2)

            HStack(spacing: 0) {
                if isRunning {
                    Spacer(minLength: 0)
                }

                ZStack {
                    thumbShape
                        .fill(
                            LinearGradient(
                                colors: [tokens.keycapTop, tokens.keycapBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(
                            thumbShape.strokeBorder(
                                isRunning ? tokens.goodAccent.opacity(0.65) : tokens.chassisBorder,
                                lineWidth: 0.9
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(tokens.isDark ? 0.42 : 0.16),
                            radius: 1.5,
                            x: 0,
                            y: 1
                        )

                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(isRunning ? tokens.goodAccent : tokens.displayUnlitCell)
                            .frame(width: 2.5, height: 10)
                            .shadow(color: isRunning ? tokens.goodAccent.opacity(0.75) : .clear, radius: 2.5)

                        Text(isRunning ? "ON" : "OFF")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(isRunning ? tokens.primaryText : tokens.secondaryText)
                    }
                }
                .frame(width: 31, height: 20)

                if !isRunning {
                    Spacer(minLength: 0)
                }
            }
            .padding(2.5)
        }
        .frame(width: 62, height: 25)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.80), value: isRunning)
    }
}

// MARK: - 4. Themed Pill Button Style

enum ThemedPillButtonVariant: Sendable {
    case standard
    case prominent
    case hardwareOrange
    case destructive
}

/// Theme-aware compact pill/keycap button style with tactile press feedback and
/// guaranteed single-line non-wrapping layout (`.fixedSize(horizontal: true, vertical: false)`).
struct ThemedPillButtonStyle: ButtonStyle {
    let tokens: PanelThemeTokens
    var variant: ThemedPillButtonVariant = .standard
    var isHovered: Bool = false
    var cornerRadius: CGFloat? = nil
    var horizontalPadding: CGFloat = 9
    var height: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        let radius = cornerRadius ?? tokens.controlCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let palette = resolvedPalette(isPressed: configuration.isPressed)

        configuration.label
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(palette.background, in: shape)
            .overlay(shape.strokeBorder(palette.border, lineWidth: tokens.isHardware ? 0.9 : 0.65))
            .shadow(
                color: palette.shadow,
                radius: configuration.isPressed ? 0.5 : (tokens.isHardware ? 1.5 : 3),
                x: 0,
                y: configuration.isPressed ? 0 : 1
            )
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .offset(y: (tokens.isHardware && configuration.isPressed) ? 0.5 : 0)
            .contentShape(shape)
    }

    private struct Palette {
        let background: AnyShapeStyle
        let foreground: Color
        let border: Color
        let shadow: Color
    }

    private func resolvedPalette(isPressed: Bool) -> Palette {
        switch variant {
        case .standard:
            if tokens.isHardware {
                let top = isPressed ? tokens.keycapBottom : (isHovered ? tokens.cardHoverBackground : tokens.keycapTop)
                let bottom = isPressed ? tokens.recessedWell : tokens.keycapBottom
                return Palette(
                    background: AnyShapeStyle(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)),
                    foreground: tokens.primaryText,
                    border: tokens.chassisBorder,
                    shadow: Color.black.opacity(tokens.isDark ? 0.30 : 0.08)
                )
            } else if tokens.isLiquid {
                let fill = isPressed
                    ? tokens.activeSegmentBackground
                    : (isHovered ? tokens.cardHoverBackground : tokens.cardBackground)
                return Palette(
                    background: AnyShapeStyle(fill),
                    foreground: tokens.primaryText,
                    border: isHovered ? tokens.cardSpecularTop : tokens.cardBorder,
                    shadow: Color.black.opacity(tokens.isDark ? 0.18 : 0.04)
                )
            } else {
                let alpha = isPressed ? (tokens.isDark ? 0.20 : 0.14) : (isHovered ? (tokens.isDark ? 0.15 : 0.095) : (tokens.isDark ? 0.09 : 0.055))
                let tint = tokens.isDark ? Color(hex: 0x94B8E8) : Color(hex: 0x0F172A)
                return Palette(
                    background: AnyShapeStyle(tint.opacity(alpha)),
                    foreground: tokens.primaryText,
                    border: isHovered ? tokens.cardSpecularTop : tokens.cardBorder,
                    shadow: .clear
                )
            }

        case .prominent:
            let base = tokens.primaryAccent
            let opacity = isPressed ? 0.85 : (isHovered ? 0.96 : 0.90)
            let fg: Color = (tokens.isDark && tokens.theme != .tactileHardware) ? Color(hex: 0x08101C) : Color.white
            return Palette(
                background: AnyShapeStyle(base.opacity(opacity)),
                foreground: fg,
                border: base.opacity(0.65),
                shadow: base.opacity(tokens.isDark ? 0.28 : 0.20)
            )

        case .hardwareOrange:
            let base = tokens.hardwareOrange
            let top = isPressed ? base.opacity(0.84) : base
            let bottom = base.opacity(isPressed ? 0.78 : 0.88)
            return Palette(
                background: AnyShapeStyle(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)),
                foreground: Color.white,
                border: Color.white.opacity(tokens.isDark ? 0.20 : 0.28),
                shadow: base.opacity(isHovered ? 0.40 : 0.24)
            )

        case .destructive:
            let base = tokens.dangerAccent
            let bgOpacity = isPressed ? 0.26 : (isHovered ? 0.20 : 0.13)
            return Palette(
                background: AnyShapeStyle(base.opacity(bgOpacity)),
                foreground: base,
                border: base.opacity(isHovered ? 0.45 : 0.28),
                shadow: .clear
            )
        }
    }
}

// MARK: - 5. Floating Toast Pill (Zero-Layout-Shift Overlay)

/// Zero-layout-shift transient status pill designed to sit in an `.overlay(alignment: .top)`:
/// - `.liquidKinetic`: Dynamic Island frosted dark pill at top center
/// - `.classic`: Slim navy/slate pill with subtle rim
/// - `.tactileHardware`: Dark hardware ticker with Braun Signal Orange LED dot
struct FloatingToastPill: View {
    let message: String
    var systemImage: String? = nil
    var isError: Bool = false
    let tokens: PanelThemeTokens

    var body: some View {
        let accentDot = isError
            ? tokens.dangerAccent
            : (tokens.isHardware ? tokens.hardwareOrange : tokens.downloadAccent)

        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accentDot)
            } else {
                Circle()
                    .fill(accentDot)
                    .frame(width: 6, height: 6)
                    .shadow(color: accentDot.opacity(0.75), radius: 3)
            }

            Text(message)
                .font(
                    tokens.isHardware
                        ? .system(size: 10.5, weight: .medium, design: .monospaced)
                        : .system(size: 11, weight: .medium)
                )
                .foregroundStyle(tokens.toastForeground)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, tokens.isLiquid ? 12 : 10)
        .padding(.vertical, tokens.isLiquid ? 6 : 5)
        .background {
            if tokens.isHardware {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape
                    .fill(tokens.toastBackground)
                    .overlay(shape.strokeBorder(tokens.toastBorder, lineWidth: 0.9))
            } else {
                Capsule(style: .continuous)
                    .fill(tokens.toastBackground)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(tokens.toastBorder, lineWidth: 0.75)
                    )
            }
        }
        .shadow(
            color: Color.black.opacity(tokens.isDark ? 0.42 : 0.22),
            radius: tokens.isLiquid ? 12 : 7,
            x: 0,
            y: tokens.isLiquid ? 5 : 3
        )
        .allowsHitTesting(false)
    }
}

// MARK: - 6. Themed Meter Bar (Smooth Capsule vs 24-Cell Hardware Gauge)

/// Progress / traffic / quota meter bar supporting both single-channel and dual-split modes:
/// - `.classic` & `.liquidKinetic`: Smooth rounded capsule bar
/// - `.tactileHardware`: 24-cell segmented hardware LED/LCD gauge bar
struct ThemedMeterBar: View {
    let primaryRatio: Double
    let secondaryRatio: Double
    let primaryColor: Color
    let secondaryColor: Color?
    let tokens: PanelThemeTokens
    var height: CGFloat = 5
    var segmentCount: Int = 24
    var usesDisplaySurfacePalette: Bool = false

    /// Single-channel initializer (e.g. subscription quota usage).
    init(
        value: Double,
        color: Color? = nil,
        tokens: PanelThemeTokens,
        height: CGFloat = 5,
        segmentCount: Int = 24,
        usesDisplaySurfacePalette: Bool = false
    ) {
        let clamped = min(max(value, 0.0), 1.0)
        self.primaryRatio = clamped
        self.secondaryRatio = 0.0
        self.primaryColor = color ?? (
            usesDisplaySurfacePalette
                ? tokens.displayQuotaColor(for: clamped)
                : tokens.quotaColor(for: clamped)
        )
        self.secondaryColor = nil
        self.tokens = tokens
        self.height = height
        self.segmentCount = max(4, segmentCount)
        self.usesDisplaySurfacePalette = usesDisplaySurfacePalette
    }

    /// Dual-split initializer (e.g. downlink + uplink session ratio).
    init(
        primaryRatio: Double,
        secondaryRatio: Double,
        primaryColor: Color? = nil,
        secondaryColor: Color? = nil,
        tokens: PanelThemeTokens,
        height: CGFloat = 5,
        segmentCount: Int = 24,
        usesDisplaySurfacePalette: Bool = false
    ) {
        let p = min(max(primaryRatio, 0.0), 1.0)
        let s = min(max(secondaryRatio, 0.0), max(0.0, 1.0 - p))
        self.primaryRatio = p
        self.secondaryRatio = s
        self.primaryColor = primaryColor ?? tokens.downloadAccent
        self.secondaryColor = secondaryColor ?? tokens.uploadAccent
        self.tokens = tokens
        self.height = height
        self.segmentCount = max(4, segmentCount)
        self.usesDisplaySurfacePalette = usesDisplaySurfacePalette
    }

    var body: some View {
        if tokens.isHardware {
            hardwareSegmentedBar
        } else {
            smoothCapsuleBar
        }
    }

    private var smoothCapsuleBar: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let primaryWidth = totalWidth * primaryRatio
            let secondaryWidth = totalWidth * secondaryRatio

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(tokens.primaryText.opacity(tokens.isDark ? 0.10 : 0.08))

                HStack(spacing: secondaryWidth > 0.5 && primaryWidth > 0.5 ? 1.5 : 0) {
                    if primaryWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(primaryColor)
                            .frame(width: max(height, primaryWidth))
                            .shadow(
                                color: tokens.isLiquid ? primaryColor.opacity(0.45) : .clear,
                                radius: tokens.isLiquid ? 3 : 0
                            )
                    }

                    if let secondaryColor, secondaryWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(secondaryColor)
                            .frame(width: max(height * 0.8, secondaryWidth))
                    }
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .frame(height: height)
    }

    private var hardwareSegmentedBar: some View {
        let count = segmentCount
        let primaryCells = Int((primaryRatio * Double(count)).rounded(.toNearestOrAwayFromZero))
        let secondaryCells = secondaryColor != nil
            ? Int((secondaryRatio * Double(count)).rounded(.toNearestOrAwayFromZero))
            : 0
        let totalLit = min(count, primaryCells + secondaryCells)
        let unlitColor = usesDisplaySurfacePalette
            ? tokens.displayUnlitCell
            : (tokens.isDark ? Color.white.opacity(0.09) : Color(hex: 0x18181B, opacity: 0.11))

        return HStack(spacing: 1.5) {
            ForEach(0..<count, id: \.self) { index in
                let cellColor: Color = {
                    if index < primaryCells {
                        return primaryColor
                    } else if index < totalLit, let secondaryColor {
                        return secondaryColor
                    } else {
                        return unlitColor
                    }
                }()

                RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                    .fill(cellColor)
            }
        }
        .frame(height: max(height, 6))
    }
}

// MARK: - 7. Ping Sweep Overlay (URLTest Active Scanline)

/// Luminous sweeping scanline overlay shown over a proxy group row/card while `isTesting == true`.
/// 0% Idle Energy Rule: `TimelineView` pauses immediately when `!isTesting || !isVisible || accessibilityReduceMotion`.
struct PingSweepOverlay: View {
    let isTesting: Bool
    var isVisible: Bool = true
    let tokens: PanelThemeTokens
    var cornerRadius: CGFloat = 10

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shouldAnimate: Bool {
        isTesting && isVisible && !reduceMotion
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let sweepColor = tokens.isHardware ? tokens.hardwareOrange : tokens.downloadAccent

        Group {
            if !isTesting {
                EmptyView()
            } else if reduceMotion {
                // Reduced-motion static feedback ring (0% continuous timer)
                shape
                    .strokeBorder(sweepColor.opacity(0.45), lineWidth: 1.0)
                    .background(sweepColor.opacity(tokens.isDark ? 0.08 : 0.06), in: shape)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimate)) { context in
                    let period: Double = 1.15
                    let t = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: period) / period

                    Canvas { ctx, size in
                        guard size.width > 1, size.height > 1 else { return }
                        let bandWidth = max(36.0, size.width * 0.34)
                        let centerX = CGFloat(t) * (size.width + bandWidth) - bandWidth * 0.5
                        let startX = centerX - bandWidth * 0.5
                        let endX = centerX + bandWidth * 0.5

                        let gradient = Gradient(stops: [
                            .init(color: sweepColor.opacity(0.0), location: 0.0),
                            .init(color: sweepColor.opacity(tokens.isDark ? 0.16 : 0.12), location: 0.42),
                            .init(color: sweepColor.opacity(tokens.isDark ? 0.38 : 0.26), location: 0.50),
                            .init(color: sweepColor.opacity(tokens.isDark ? 0.14 : 0.10), location: 0.58),
                            .init(color: sweepColor.opacity(0.0), location: 1.0)
                        ])

                        ctx.fill(
                            Path(CGRect(origin: .zero, size: size)),
                            with: .linearGradient(
                                gradient,
                                startPoint: CGPoint(x: startX, y: 0),
                                endPoint: CGPoint(x: endX, y: 0)
                            )
                        )

                        // Crisp leading scanline filament
                        var line = Path()
                        line.move(to: CGPoint(x: centerX, y: 0))
                        line.addLine(to: CGPoint(x: centerX, y: size.height))
                        ctx.stroke(
                            line,
                            with: .color(sweepColor.opacity(tokens.isDark ? 0.65 : 0.48)),
                            style: StrokeStyle(lineWidth: 1.0)
                        )
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(sweepColor.opacity(0.28), lineWidth: 0.75))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 8. Tactile Hardware Material Overlays (Brushed Aluminum & Glass Sheen)

/// Statically cached 2× Retina brushed aluminum vertical micro-grain tile + top machined bevel highlight.
/// Zero third-party dependencies, < 1 KB GPU-tiled texture, 0% idle CPU, non-interactive.
struct HardwareBrushedMetalOverlay: View {
    let isDark: Bool

    private static let darkTile: CGImage? = makeBrushedMetalTile(isDark: true)
    private static let lightTile: CGImage? = makeBrushedMetalTile(isDark: false)

    var body: some View {
        ZStack(alignment: .top) {
            if let tile = isDark ? Self.darkTile : Self.lightTile {
                Image(decorative: tile, scale: 2.0)
                    .resizable(resizingMode: .tile)
            }

            Rectangle()
                .fill(Color.white.opacity(isDark ? 0.08 : 0.85))
                .frame(height: 1)
        }
        .allowsHitTesting(false)
    }

    /// Generates a 6×2 px (3×1 pt @2x) vertical micro-brushed strand tile:
    /// - x=0..1: bright strand
    /// - x=2..3: dark strand
    /// - x=4..5: transparent gap
    private static func makeBrushedMetalTile(isDark: Bool) -> CGImage? {
        let width = 6
        let height = 2
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        if isDark {
            // Dark carbon (1.0x moderate): bright white 0.028, dark black 0.055
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.028)
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: height))

            ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.055)
            ctx.fill(CGRect(x: 2, y: 0, width: 2, height: height))
        } else {
            // Light anodized aluminum (0.62x gentle): bright white 0.16, dark rgb(48,44,36) 0.022
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: height))

            ctx.setFillColor(
                red: 48.0 / 255.0,
                green: 44.0 / 255.0,
                blue: 36.0 / 255.0,
                alpha: 0.022
            )
            ctx.fill(CGRect(x: 2, y: 0, width: 2, height: height))
        }

        return ctx.makeImage()
    }
}

/// Diagonal top-left glass reflection sheen for Tactile Hardware reflective LCD / obsidian OLED bays.
struct HardwareDisplaySheenOverlay: View {
    let isDark: Bool

    var body: some View {
        LinearGradient(
            stops: isDark
                ? [
                    .init(color: Color.white.opacity(0.07), location: 0.0),
                    .init(color: Color.white.opacity(0.015), location: 0.34),
                    .init(color: .clear, location: 0.44)
                ]
                : [
                    .init(color: Color.white.opacity(0.30), location: 0.0),
                    .init(color: Color.white.opacity(0.05), location: 0.36),
                    .init(color: .clear, location: 0.46)
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .allowsHitTesting(false)
    }
}
