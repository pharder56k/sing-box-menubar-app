import Foundation

public struct CoreVersion: Equatable, Sendable {
    public let version: String
    public let apiVersion: Int32

    public init(version: String, apiVersion: Int32 = 0) {
        self.version = version
        self.apiVersion = apiVersion
    }
}

public struct CoreStatus: Equatable, Sendable {
    public let memory: UInt64
    public let goroutines: Int32
    public let connectionsIn: Int32
    public let connectionsOut: Int32
    public let trafficAvailable: Bool
    /// Raw uplink bytes over the reporting interval.
    public let uplink: Int64
    /// Raw downlink bytes over the reporting interval.
    public let downlink: Int64
    public let uplinkTotal: Int64
    public let downlinkTotal: Int64
    /// Interval in seconds used by SubscribeStatus so consumers can compute bytes/sec accurately.
    public let intervalSeconds: Double

    public var uplinkBytesPerSecond: Double {
        Double(max(0, uplink)) / max(intervalSeconds, 0.1)
    }

    public var downlinkBytesPerSecond: Double {
        Double(max(0, downlink)) / max(intervalSeconds, 0.1)
    }

    public init(
        memory: UInt64 = 0,
        goroutines: Int32 = 0,
        connectionsIn: Int32 = 0,
        connectionsOut: Int32 = 0,
        trafficAvailable: Bool = false,
        uplink: Int64 = 0,
        downlink: Int64 = 0,
        uplinkTotal: Int64 = 0,
        downlinkTotal: Int64 = 0,
        intervalSeconds: Double = 1.0
    ) {
        self.memory = memory
        self.goroutines = goroutines
        self.connectionsIn = connectionsIn
        self.connectionsOut = connectionsOut
        self.trafficAvailable = trafficAvailable
        self.uplink = uplink
        self.downlink = downlink
        self.uplinkTotal = uplinkTotal
        self.downlinkTotal = downlinkTotal
        self.intervalSeconds = intervalSeconds
    }
}

public struct ProxyGroupItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let type: String
    public let urlTestTime: Int64
    public let urlTestDelay: Int32

    private static let builtinNonProxyTypes: Set<String> = ["direct", "block", "reject", "dns"]
    private static let nestedGroupTypes: Set<String> = ["selector", "urltest", "fallback"]

    /// True for built-in non-proxy outbounds (`direct`, `block`, `reject`, `dns`) that have no meaningful proxy latency.
    public var isBuiltinNonProxy: Bool {
        Self.builtinNonProxyTypes.contains(type.lowercased())
    }

    /// True when this item is itself a nested outbound group (`selector`, `urltest`, `fallback`).
    public var isNestedGroup: Bool {
        Self.nestedGroupTypes.contains(type.lowercased())
    }

    public init(tag: String, type: String, urlTestTime: Int64 = 0, urlTestDelay: Int32 = 0) {
        self.tag = tag
        self.type = type
        self.urlTestTime = urlTestTime
        self.urlTestDelay = urlTestDelay
    }
}

public struct ProxyGroup: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let type: String
    public let selectable: Bool
    public let selected: String
    public let isExpand: Bool
    public let items: [ProxyGroupItem]

    public var selectedItem: ProxyGroupItem? {
        items.first(where: { $0.tag == selected })
    }

    /// True when all items in the group are built-in non-proxy outbounds (`direct`, `block`, `reject`, `dns`).
    public var isPureBuiltinGroup: Bool {
        if items.isEmpty {
            return ["direct", "block", "reject", "dns"].contains(type.lowercased())
        }
        return items.allSatisfy(\.isBuiltinNonProxy)
    }

    /// True when the group contains at least one real proxy or testable nested outbound.
    public var canURLTest: Bool {
        !isPureBuiltinGroup && items.contains(where: { !$0.isBuiltinNonProxy })
    }

    /// True when the currently selected item in this group is itself a nested group (`selector`/`urltest`/`fallback`).
    public var isSelectedNestedGroup: Bool {
        selectedItem?.isNestedGroup ?? false
    }

    /// Meaningful latency for the selected item; explicitly `nil` for built-in non-proxy outbounds (`direct`/`block`/`reject`/`dns`).
    public var selectedDelay: Int32? {
        guard let item = selectedItem, !item.isBuiltinNonProxy, item.urlTestDelay > 0 else {
            return nil
        }
        return item.urlTestDelay
    }

    /// Semantic category for Settings group management.
    public enum Category: String, Equatable, Sendable {
        case utility
        case manual
        case auto
    }

    public var category: Category {
        if isPureBuiltinGroup || tag.uppercased() == "GLOBAL" {
            return .utility
        }
        if selectable {
            return .manual
        }
        return .auto
    }

    /// Concise localized category label used in Settings group management.
    public var categoryBadgeTitle: String {
        switch category {
        case .utility: return L10n.t("group.category.utility")
        case .manual: return L10n.t("group.category.manual")
        case .auto: return L10n.t("group.category.auto")
        }
    }

    public init(
        tag: String,
        type: String,
        selectable: Bool,
        selected: String,
        isExpand: Bool = false,
        items: [ProxyGroupItem]
    ) {
        self.tag = tag
        self.type = type
        self.selectable = selectable
        self.selected = selected
        self.isExpand = isExpand
        self.items = items
    }
}

public struct ClashModeSnapshot: Equatable, Sendable {
    public let modeList: [String]
    public let currentMode: String

    public init(modeList: [String], currentMode: String) {
        self.modeList = modeList
        self.currentMode = currentMode
    }
}

public enum ProxyGroupOrdering {
    private static let primaryPhrases: [String] = [
        "节点选择", "手动选择", "代理选择", "openai", "claude", "gemini", "chatgpt"
    ]
    private static let primaryWordTokens: Set<String> = [
        "proxy", "select", "manual", "ai"
    ]

    /// 4-tier smart default classification for groups without a custom order:
    /// - Tier 0: Primary user `selector` groups (e.g. `节点选择`, `Proxy`, `AI`, `OpenAI`)
    /// - Tier 1: Other selectable `selector` groups
    /// - Tier 2: Auto `urltest` / `fallback` groups
    /// - Tier 3: `GLOBAL` and pure `direct`/`block`/`reject`/`dns` utility groups
    public static func smartTier(for group: ProxyGroup) -> Int {
        if group.tag.uppercased() == "GLOBAL" || group.isPureBuiltinGroup {
            return 3
        }
        let lowerType = group.type.lowercased()
        if !group.selectable || lowerType == "urltest" || lowerType == "fallback" {
            return 2
        }
        if isPrimarySelectorTag(group.tag) {
            return 0
        }
        return 1
    }

    private static func isPrimarySelectorTag(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        if primaryPhrases.contains(where: { lower.contains($0) }) {
            return true
        }
        let tokens = lower.split { ch in
            !(ch.isASCII && (ch.isLetter || ch.isNumber))
        }.map(String.init)
        return tokens.contains(where: { primaryWordTokens.contains($0) })
    }

    /// Stable 4-tier smart default order preserving original relative order within each tier.
    public static func smartDefaultOrder(_ groups: [ProxyGroup]) -> [ProxyGroup] {
        groups.enumerated()
            .sorted { lhs, rhs in
                let lt = smartTier(for: lhs.element)
                let rt = smartTier(for: rhs.element)
                if lt != rt { return lt < rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Returns all groups ordered by `customOrder` when non-empty (with any newly discovered groups
    /// appended in `smartDefaultOrder`), or `smartDefaultOrder` when `customOrder` is empty.
    public static func allOrdered(_ groups: [ProxyGroup], customOrder: [String]) -> [ProxyGroup] {
        guard !customOrder.isEmpty else {
            return smartDefaultOrder(groups)
        }
        var seen = Set<String>()
        var placed: [ProxyGroup] = []
        for tag in customOrder where seen.insert(tag).inserted {
            if let match = groups.first(where: { $0.tag == tag }) {
                placed.append(match)
            }
        }
        let placedTags = Set(placed.map(\.tag))
        let remaining = groups.filter { !placedTags.contains($0.tag) }
        return placed + smartDefaultOrder(remaining)
    }

    /// Returns visible groups ordered by `customOrder` (or 4-tier smart default when empty),
    /// excluding any tags present in `hiddenTags`.
    public static func ordered(
        _ groups: [ProxyGroup],
        customOrder: [String],
        hiddenTags: Set<String> = []
    ) -> [ProxyGroup] {
        let sorted = allOrdered(groups, customOrder: customOrder)
        guard !hiddenTags.isEmpty else { return sorted }
        return sorted.filter { !hiddenTags.contains($0.tag) }
    }

    /// Backward-compatible overload mapping legacy `pinnedTags` to `customOrder`.
    public static func ordered(_ groups: [ProxyGroup], pinnedTags: [String]) -> [ProxyGroup] {
        ordered(groups, customOrder: pinnedTags, hiddenTags: [])
    }

    /// Picks the first visible selectable non-utility group for initial auto-expansion
    /// so read-only `urltest` or pure `direct`/`block` groups are never auto-expanded.
    public static func defaultAutoExpandTag(in orderedGroups: [ProxyGroup]) -> String? {
        orderedGroups.first(where: {
            $0.selectable && !$0.isPureBuiltinGroup && $0.tag.uppercased() != "GLOBAL"
        })?.tag
    }

    /// Computes a deterministic non-zero height for the outbound groups scroll area so SwiftUI
    /// inside a fixed-sizing `NSHostingView` never collapses the `ScrollView` to 0pt.
    public static func naturalListHeight(
        groups: [ProxyGroup],
        expandedTags: Set<String>
    ) -> Double {
        guard !groups.isEmpty else { return 0.0 }
        var total = 0.0
        for group in groups {
            // Group header row (~35pt) + hairline (0.5pt)
            total += 35.5
            if expandedTags.contains(group.tag) {
                // Each node row (~27pt) + spacing (2pt) + bottom padding (8pt)
                total += Double(group.items.count) * 29.0 + 8.0
            }
        }
        return max(total, 38.0)
    }

    public static func estimatedListHeight(
        groups: [ProxyGroup],
        expandedTags: Set<String>,
        maxHeight: Double = 240.0
    ) -> Double {
        let natural = naturalListHeight(groups: groups, expandedTags: expandedTags)
        guard natural > 0 else { return 0.0 }
        return min(natural, maxHeight)
    }
}

public enum ConnectionState: Equatable, Sendable {
    case connecting
    case connected
    case stopped
    case disconnected(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var errorMessage: String? {
        if case .disconnected(let msg) = self { return msg }
        return nil
    }
}

public struct PanelRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public var maxY: Double { y + height }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum FloatingPanelGeometry {
    /// Computes the panel's maximum height capped by `min(absoluteMaxHeight, visibleHeight - screenMargin)`.
    public static func maxPanelHeight(
        visibleScreenHeight: Double,
        absoluteMaxHeight: Double = 760.0,
        screenMargin: Double = 80.0,
        minHeight: Double = 360.0
    ) -> Double {
        max(minHeight, min(absoluteMaxHeight, visibleScreenHeight - screenMargin))
    }

    /// Computes the locked top Y coordinate `min(buttonMinY, visibleMaxY) - menuBarGap` below the menu bar.
    public static func anchorTopY(
        buttonMinY: Double,
        visibleFrameMaxY: Double,
        menuBarGap: Double = 6.0
    ) -> Double {
        min(buttonMinY, visibleFrameMaxY) - menuBarGap
    }

    /// Allocates exact groups scroll height and total panel height from real measured chrome & groups heights,
    /// guaranteeing total content height never overflows the panel and never undercuts chrome + visible list.
    public static func layoutHeights(
        chromeHeight: Double,
        groupsContentHeight: Double,
        maxPanelHeight: Double,
        minPanelHeight: Double = 280.0
    ) -> (groupsScrollHeight: Double, panelHeight: Double, isScrollable: Bool) {
        let safeChrome = max(0.0, chromeHeight)
        let safeGroups = max(0.0, groupsContentHeight)
        let maxGroupsHeight = max(0.0, maxPanelHeight - safeChrome)
        let groupsScrollHeight = min(safeGroups, maxGroupsHeight)
        let isScrollable = safeGroups > maxGroupsHeight + 1.0
        let rawPanelHeight = safeChrome + groupsScrollHeight
        let panelHeight = min(maxPanelHeight, max(minPanelHeight, ceil(rawPanelHeight)))
        return (groupsScrollHeight, panelHeight, isScrollable)
    }

    /// Computes a resized frame strictly pinned to `anchorTopY` so `result.maxY == anchorTopY`
    /// on both expand (grow) and collapse (shrink).
    public static func resizedFrame(
        originX: Double,
        anchorTopY: Double,
        width: Double,
        preferredHeight: Double,
        minHeight: Double = 280.0,
        maxHeight: Double
    ) -> PanelRect {
        let clampedHeight = min(max(ceil(preferredHeight), minHeight), maxHeight)
        let originY = anchorTopY - clampedHeight
        return PanelRect(x: originX, y: originY, width: width, height: clampedHeight)
    }
}

/// Calibrated HTTP/TLS URLTest latency rating tiers and inline indicator bar scaling.
public enum LatencyTier: Equatable, Sendable {
    /// `< 250 ms`: fast / optimal proxy latency
    case good
    /// `250 ... 500 ms`: normal trans-Pacific / US West HTTP/TLS URLTest latency
    case normal
    /// `> 500 ms` (or timeout): slow / degraded latency
    case slow
}

public enum LatencyRating {
    public static func tier(for ms: Int32) -> LatencyTier {
        if ms > 0 && ms < 250 { return .good }
        if ms >= 250 && ms <= 500 { return .normal }
        return .slow
    }

    /// Faster nodes fill a longer bar (`1.0 - ms / 700.0` clamped to `[0.15, 1.0]`),
    /// so ~393 ms yields a clean mid-length amber bar and >500 ms yields a short red warning bar.
    public static func barFraction(for ms: Int32) -> Double {
        guard ms > 0 else { return 0.15 }
        return max(0.15, min(1.0, 1.0 - Double(ms) / 700.0))
    }
}
