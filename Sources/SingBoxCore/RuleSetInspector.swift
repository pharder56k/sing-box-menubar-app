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
