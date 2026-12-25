import Foundation

public struct SpeedSample: Equatable, Sendable {
    public let timestamp: Date
    public let uplinkBytesPerSecond: Double
    public let downlinkBytesPerSecond: Double

    public init(timestamp: Date, uplinkBytesPerSecond: Double, downlinkBytesPerSecond: Double) {
        self.timestamp = timestamp
        self.uplinkBytesPerSecond = max(0, uplinkBytesPerSecond)
        self.downlinkBytesPerSecond = max(0, downlinkBytesPerSecond)
    }
}

public struct SmoothedSpeed: Equatable, Sendable {
    public let uplinkBytesPerSecond: Double
    public let downlinkBytesPerSecond: Double

    public static let zero = SmoothedSpeed(uplinkBytesPerSecond: 0, downlinkBytesPerSecond: 0)

    public var isIdle: Bool {
        uplinkBytesPerSecond < SpeedSmoother.idleThresholdBytesPerSecond &&
        downlinkBytesPerSecond < SpeedSmoother.idleThresholdBytesPerSecond
    }
}

public struct SpeedSmoother: Sendable {
    public static let idleThresholdBytesPerSecond: Double = 1024.0

    public let windowDuration: TimeInterval
    public let maxHistoryCount: Int

    private var windowSamples: [SpeedSample] = []
    public private(set) var history: [SpeedSample] = []

    public init(windowDuration: TimeInterval = 3.0, maxHistoryCount: Int = 40) {
        self.windowDuration = max(0.5, windowDuration)
        self.maxHistoryCount = max(2, maxHistoryCount)
    }

    @discardableResult
    public mutating func addSample(
        uplinkBytesPerSecond: Double,
        downlinkBytesPerSecond: Double,
        at timestamp: Date = Date()
    ) -> SmoothedSpeed {
        let sample = SpeedSample(
            timestamp: timestamp,
            uplinkBytesPerSecond: uplinkBytesPerSecond,
            downlinkBytesPerSecond: downlinkBytesPerSecond
        )
        windowSamples.append(sample)
        pruneWindow(relativeTo: timestamp)

        let smoothed = currentSpeed(at: timestamp)
        history.append(
            SpeedSample(
                timestamp: timestamp,
                uplinkBytesPerSecond: smoothed.uplinkBytesPerSecond,
                downlinkBytesPerSecond: smoothed.downlinkBytesPerSecond
            )
        )
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }
        return smoothed
    }

    public mutating func reset() {
        windowSamples.removeAll()
        history.removeAll()
    }

    public func currentSpeed(at referenceDate: Date? = nil) -> SmoothedSpeed {
        let ref = referenceDate ?? windowSamples.last?.timestamp ?? Date()
        let cutoff = ref.addingTimeInterval(-windowDuration)
        let active = windowSamples.filter { $0.timestamp >= cutoff }
        guard !active.isEmpty else { return .zero }

        let upSum = active.reduce(0.0) { $0 + $1.uplinkBytesPerSecond }
        let downSum = active.reduce(0.0) { $0 + $1.downlinkBytesPerSecond }
        let count = Double(active.count)
        return SmoothedSpeed(
            uplinkBytesPerSecond: upSum / count,
            downlinkBytesPerSecond: downSum / count
        )
    }

    private mutating func pruneWindow(relativeTo referenceDate: Date) {
        let cutoff = referenceDate.addingTimeInterval(-windowDuration)
        windowSamples.removeAll { $0.timestamp < cutoff }
    }

    // MARK: - Formatting

    /// Compact menubar formatting: `0B`, `512B`, `184K`, `2.4M`, `1.2G`.
    public static func formatMenuBarRate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0

        if value < kb {
            return String(format: "%.0fB", value)
        } else if value < mb {
            let k = value / kb
            return k >= 10 ? String(format: "%.0fK", k) : String(format: "%.1fK", k)
        } else if value < gb {
            let m = value / mb
            return m >= 100 ? String(format: "%.0fM", m) : String(format: "%.1fM", m)
        } else {
            let g = value / gb
            return String(format: "%.1fG", g)
        }
    }

    /// Panel telemetry formatting: `0 B/s`, `512 B/s`, `184 KB/s`, `2.4 MB/s`.
    public static func formatPanelRate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0

        if value < kb {
            return String(format: "%.0f B/s", value)
        } else if value < mb {
            let k = value / kb
            return k >= 100 ? String(format: "%.0f KB/s", k) : String(format: "%.1f KB/s", k)
        } else if value < gb {
            let m = value / mb
            return m >= 100 ? String(format: "%.0f MB/s", m) : String(format: "%.2f MB/s", m)
        } else {
            let g = value / gb
            return String(format: "%.2f GB/s", g)
        }
    }

    /// Byte count formatting for memory and total session traffic: `48.2 MB`, `1.42 GB`.
    public static func formatByteCount(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let tb = gb * 1024.0

        if value < kb {
            return String(format: "%.0f B", value)
        } else if value < mb {
            return String(format: "%.1f KB", value / kb)
        } else if value < gb {
            return String(format: "%.1f MB", value / mb)
        } else if value < tb {
            return String(format: "%.2f GB", value / gb)
        } else {
            return String(format: "%.2f TB", value / tb)
        }
    }
}
