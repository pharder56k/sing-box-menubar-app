import Foundation

public struct RuleSetEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let type: String
    public let format: String
    public let updateInterval: String?
    public let downloadDetour: String?
    public let sourceDisplay: String?

    public var isRemote: Bool {
        type.lowercased() == "remote"
    }

    public init(
        tag: String,
        type: String,
        format: String,
        updateInterval: String? = nil,
        downloadDetour: String? = nil,
        sourceDisplay: String? = nil
    ) {
        self.tag = tag
        self.type = type
        self.format = format
        self.updateInterval = updateInterval
        self.downloadDetour = downloadDetour
        self.sourceDisplay = sourceDisplay
    }
}

public struct CacheFileInspection: Equatable, Codable, Sendable {
    public let enabled: Bool
    public let resolvedPath: String
    public let exists: Bool
    public let fileSizeBytes: UInt64?
    public let lastModified: Date?

    public init(
        enabled: Bool,
        resolvedPath: String,
        exists: Bool,
        fileSizeBytes: UInt64?,
        lastModified: Date?
    ) {
        self.enabled = enabled
        self.resolvedPath = resolvedPath
        self.exists = exists
        self.fileSizeBytes = fileSizeBytes
        self.lastModified = lastModified
    }
}

public struct RuleSetInspectionReport: Equatable, Codable, Sendable {
    public let configPath: String
    public let entries: [RuleSetEntry]
    public let cacheFile: CacheFileInspection
    public let inspectedAt: Date

    public var remoteCount: Int {
        entries.filter(\.isRemote).count
    }

    public var localCount: Int {
        entries.count - remoteCount
    }

    public var hasMixedTypes: Bool {
        remoteCount > 0 && localCount > 0
    }

    /// Most frequent non-empty `updateInterval` across remote rule-sets.
    /// Ties are broken stably by first appearance order in `entries`.
    public var dominantRemoteUpdateInterval: String? {
        var counts: [String: Int] = [:]
        var firstSeenOrder: [String] = []
        for entry in entries where entry.isRemote {
            guard let normalized = entry.updateInterval?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !normalized.isEmpty else {
                continue
            }
            if counts[normalized] == nil {
                firstSeenOrder.append(normalized)
            }
            counts[normalized, default: 0] += 1
        }

        var bestValue: String?
        var bestCount = 0
        for value in firstSeenOrder {
            let count = counts[value] ?? 0
            if count > bestCount {
                bestCount = count
                bestValue = value
            }
        }
        return bestValue
    }

    /// True when at least one remote rule-set exists and every remote rule-set shares
    /// `dominantRemoteUpdateInterval` with no missing or differing intervals.
    public var hasUniformRemoteUpdateInterval: Bool {
        guard let dominant = dominantRemoteUpdateInterval else { return false }
        let remoteEntries = entries.filter(\.isRemote)
        guard !remoteEntries.isEmpty else { return false }
        return remoteEntries.allSatisfy { entry in
            entry.updateInterval?.trimmingCharacters(in: .whitespacesAndNewlines) == dominant
        }
    }

    /// True only for remote entries whose own non-empty `updateInterval` differs from `dominantRemoteUpdateInterval`.
    public func isNonDefaultInterval(for entry: RuleSetEntry) -> Bool {
        guard entry.isRemote,
              let dominant = dominantRemoteUpdateInterval,
              let normalized = entry.updateInterval?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalized.isEmpty else {
            return false
        }
        return normalized != dominant
    }

    public init(
        configPath: String,
        entries: [RuleSetEntry],
        cacheFile: CacheFileInspection,
        inspectedAt: Date = Date()
    ) {
        self.configPath = configPath
        self.entries = entries
        self.cacheFile = cacheFile
        self.inspectedAt = inspectedAt
    }
}

public enum RuleSetInspectorError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return L10n.f("core_error.config_file_not_found", path)
        case .invalidJSON(let detail):
            return L10n.f("core_error.config_invalid_json", detail)
        }
    }
}

/// Strictly read-only inspector for sing-box `route.rule_set` and `experimental.cache_file` (`cache.db`).
public enum RuleSetInspector {
    /// Formats a sing-box `update_interval` token (e.g. `"3d"`, `"24h"`, `"30m"`, `"1d12h"`)
    /// into a concise human-readable label in the requested language (`zh-Hans` or `en`).
    public static func formatUpdateInterval(_ raw: String, languageCode: String = L10n.effectiveCode) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if trimmed.count >= 2,
           let unit = trimmed.last?.lowercased().first {
            let digits = String(trimmed.dropLast())
            if !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) {
                switch unit {
                case "d":
                    return L10n.f("ruleset.interval.every_days", languageCode: languageCode, digits)
                case "h":
                    return L10n.f("ruleset.interval.every_hours", languageCode: languageCode, digits)
                case "m":
                    return L10n.f("ruleset.interval.every_minutes", languageCode: languageCode, digits)
                case "s":
                    return L10n.f("ruleset.interval.every_seconds", languageCode: languageCode, digits)
                default:
                    break
                }
            }
        }
        return L10n.f("ruleset.interval.every_raw", languageCode: languageCode, trimmed)
    }

    public static func inspect(path rawPath: String, fileManager: FileManager = .default) throws -> RuleSetInspectionReport {
        let expanded = (rawPath as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory) else {
            throw RuleSetInspectorError.fileNotFound(expanded)
        }

        let configFilePath: String
        let configDirectory: URL
        if isDirectory.boolValue {
            configDirectory = URL(fileURLWithPath: expanded, isDirectory: true)
            configFilePath = configDirectory.appendingPathComponent("config.json").path
            guard fileManager.fileExists(atPath: configFilePath) else {
                throw RuleSetInspectorError.fileNotFound(configFilePath)
            }
        } else {
            configFilePath = expanded
            configDirectory = URL(fileURLWithPath: expanded).deletingLastPathComponent()
        }

        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: configFilePath))
        } catch {
            throw RuleSetInspectorError.invalidJSON(error.localizedDescription)
        }

        return try parse(
            jsonData: data,
            configPath: configFilePath,
            configDirectory: configDirectory,
            fileManager: fileManager
        )
    }

    public static func parse(
        jsonData: Data,
        configPath: String,
        configDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> RuleSetInspectionReport {
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
        } catch {
            throw RuleSetInspectorError.invalidJSON(error.localizedDescription)
        }
        guard let root = rawObject as? [String: Any] else {
            throw RuleSetInspectorError.invalidJSON(L10n.t("core_error.json_root_must_be_object"))
        }

        var entries: [RuleSetEntry] = []
        if let route = root["route"] as? [String: Any],
           let ruleSets = route["rule_set"] as? [[String: Any]] {
            for item in ruleSets {
                guard let tag = item["tag"] as? String, !tag.isEmpty else { continue }
                let type = (item["type"] as? String) ?? "local"
                let format = (item["format"] as? String) ?? "binary"
                let updateInterval = item["update_interval"] as? String
                let downloadDetour = item["download_detour"] as? String

                var sourceDisplay: String?
                if let urlStr = item["url"] as? String, let parsed = URL(string: urlStr) {
                    // Never expose query tokens or userinfo from remote URLs.
                    let host = parsed.host ?? ""
                    let last = parsed.lastPathComponent
                    sourceDisplay = [host, last].filter { !$0.isEmpty }.joined(separator: "/")
                } else if let localPath = item["path"] as? String {
                    sourceDisplay = (localPath as NSString).lastPathComponent
                }

                entries.append(
                    RuleSetEntry(
                        tag: tag,
                        type: type,
                        format: format,
                        updateInterval: updateInterval,
                        downloadDetour: downloadDetour,
                        sourceDisplay: sourceDisplay
                    )
                )
            }
        }

        let experimental = root["experimental"] as? [String: Any]
        let cacheFileDict = experimental?["cache_file"] as? [String: Any]
        let cacheEnabled = (cacheFileDict?["enabled"] as? Bool) ?? false
        let configuredCachePath = (cacheFileDict?["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedCacheURL: URL
        if let configuredCachePath, !configuredCachePath.isEmpty {
            let expandedCache = (configuredCachePath as NSString).expandingTildeInPath
            if expandedCache.hasPrefix("/") {
                resolvedCacheURL = URL(fileURLWithPath: expandedCache)
            } else {
                resolvedCacheURL = configDirectory.appendingPathComponent(expandedCache)
            }
        } else {
            resolvedCacheURL = configDirectory.appendingPathComponent("cache.db")
        }

        let cachePath = resolvedCacheURL.standardizedFileURL.path
        let exists = fileManager.fileExists(atPath: cachePath)
        var sizeBytes: UInt64?
        var modifiedDate: Date?
        if exists, let attrs = try? fileManager.attributesOfItem(atPath: cachePath) {
            if let sizeNum = attrs[.size] as? NSNumber {
                sizeBytes = sizeNum.uint64Value
            }
            modifiedDate = attrs[.modificationDate] as? Date
        }

        return RuleSetInspectionReport(
            configPath: configPath,
            entries: entries,
            cacheFile: CacheFileInspection(
                enabled: cacheEnabled,
                resolvedPath: cachePath,
                exists: exists,
                fileSizeBytes: sizeBytes,
                lastModified: modifiedDate
            )
        )
    }
}
