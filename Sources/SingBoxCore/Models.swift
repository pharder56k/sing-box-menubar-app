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

    public var selectedDelay: Int32? {
        guard let item = items.first(where: { $0.tag == selected }), item.urlTestDelay > 0 else {
            return nil
        }
        return item.urlTestDelay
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
    /// Orders proxy groups with matched `pinnedTags` first (preserving pinned order without duplicates),
    /// followed by ALL remaining groups in original order so unmatched groups are never hidden.
    public static func ordered(_ groups: [ProxyGroup], pinnedTags: [String]) -> [ProxyGroup] {
        var seenPinned = Set<String>()
        var pinned: [ProxyGroup] = []
        for tag in pinnedTags where seenPinned.insert(tag).inserted {
            if let match = groups.first(where: { $0.tag == tag }) {
                pinned.append(match)
            }
        }
        let placedTags = Set(pinned.map(\.tag))
        let others = groups.filter { !placedTags.contains($0.tag) }
        return pinned + others
    }

    /// Computes a deterministic non-zero height for the outbound groups scroll area so SwiftUI
    /// inside a fixed-sizing `NSHostingView` never collapses the `ScrollView` to 0pt.
    public static func estimatedListHeight(
        groups: [ProxyGroup],
        expandedTags: Set<String>,
        maxHeight: Double = 240.0
    ) -> Double {
        guard !groups.isEmpty else { return 0.0 }
        var total = 0.0
        for group in groups {
            // Group header row (~36pt) + hairline (0.5pt)
            total += 36.5
            if expandedTags.contains(group.tag) {
                // Each node row (~27pt) + spacing (2pt) + bottom padding (8pt)
                total += Double(group.items.count) * 29.0 + 8.0
            }
        }
        return min(max(total, 38.0), maxHeight)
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
