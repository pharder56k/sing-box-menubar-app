import Foundation

public enum SubscriptionQuotaSource: String, Codable, Equatable, Sendable {
    case headerUserinfo = "subscription_userinfo"
    case jsonBody = "json_body"

    public var displayName: String {
        switch self {
        case .headerUserinfo: return L10n.t("sub_source.header_userinfo")
        case .jsonBody: return L10n.t("sub_source.json_body")
        }
    }
}

public struct SubscriptionQuotaInfo: Codable, Equatable, Sendable {
    public let uploadBytes: UInt64
    public let downloadBytes: UInt64
    public let totalBytes: UInt64
    public let expireTimestamp: TimeInterval?
    public let source: SubscriptionQuotaSource
    public let fetchedAt: Date

    public init(
        uploadBytes: UInt64,
        downloadBytes: UInt64,
        totalBytes: UInt64,
        expireTimestamp: TimeInterval?,
        source: SubscriptionQuotaSource,
        fetchedAt: Date = Date()
    ) {
        self.uploadBytes = uploadBytes
        self.downloadBytes = downloadBytes
        self.totalBytes = totalBytes
        self.expireTimestamp = expireTimestamp
        self.source = source
        self.fetchedAt = fetchedAt
    }

    public var usedBytes: UInt64 {
        let (sum, overflow) = uploadBytes.addingReportingOverflow(downloadBytes)
        return overflow ? UInt64.max : sum
    }

    public var remainingBytes: UInt64 {
        totalBytes > usedBytes ? (totalBytes - usedBytes) : 0
    }

    public var usageRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public var expireDate: Date? {
        guard let expireTimestamp, expireTimestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: expireTimestamp)
    }

    /// Returns whole days remaining relative to `now` (0 when expired), or nil if no expiry is provided.
    public func remainingDays(relativeTo now: Date = Date()) -> Int? {
        guard let expireDate else { return nil }
        let diff = expireDate.timeIntervalSince(now)
        if diff <= 0 { return 0 }
        return Int(ceil(diff / 86_400.0))
    }

    public static func formatGigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        } else if gb >= 10 {
            return String(format: "%.1f GB", gb)
        } else {
            return String(format: "%.2f GB", gb)
        }
    }

    /// Compact formatting for stacked multi-VPS panel bars: e.g. `55.3G`, `465.7G`, `1.2T`.
    public static func formatCompactGigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1024.0 {
            return String(format: "%.1fT", gb / 1024.0)
        } else if gb >= 10.0 {
            return String(format: "%.1fG", gb)
        } else {
            return String(format: "%.2fG", gb)
        }
    }
}

public enum SubscriptionQuotaState: Equatable, Sendable {
    case unconfigured
    case loading
    case available(SubscriptionQuotaInfo)
    case unavailable(String)
    case failed(String)

    public var info: SubscriptionQuotaInfo? {
        if case .available(let info) = self { return info }
        return nil
    }
}

public struct SubscriptionQuotaSnapshot: Equatable, Sendable, Identifiable {
    public var id: String { sourceID }
    public let sourceID: String
    public let sourceName: String
    public let state: SubscriptionQuotaState
    public let quota: SubscriptionQuotaInfo?
    public let fetchedAt: Date

    public init(
        sourceID: String,
        sourceName: String,
        state: SubscriptionQuotaState,
        fetchedAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.state = state
        self.quota = state.info
        self.fetchedAt = fetchedAt
    }
}

/// Non-sensitive local cache record for a single subscription source's last known traffic quota.
/// Stores numeric quota fields only — NEVER persists subscription URLs, Bearer tokens, or secrets.
public struct CachedSubscriptionQuotaRecord: Codable, Equatable, Sendable {
    public let sourceID: String
    public let sourceName: String
    public let quota: SubscriptionQuotaInfo
    public let fetchedAt: Date

    public init(
        sourceID: String,
        sourceName: String,
        quota: SubscriptionQuotaInfo,
        fetchedAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.quota = quota
        self.fetchedAt = fetchedAt
    }
}

/// Fetches and parses subscription traffic quota from `Subscription-Userinfo` response header or JSON fallback.
/// Never logs or persists any Bearer token.
public final class SubscriptionQuotaService: @unchecked Sendable {
    private let session: URLSession
    private let ownsSession: Bool

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 15
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public static func shouldRefresh(
        frequency: SubscriptionRefreshFrequency,
        lastFetched: Date?,
        now: Date = Date()
    ) -> Bool {
        guard let interval = frequency.intervalSeconds else { return false }
        guard let lastFetched else { return true }
        return now.timeIntervalSince(lastFetched) >= interval
    }

    /// Restores cached snapshots in `enabledSources` order, using each source's current name
    /// and automatically dropping deleted or disabled sources.
    public static func restoredSnapshots(
        from cached: [CachedSubscriptionQuotaRecord],
        enabledSources: [SubscriptionSourceConfig]
    ) -> [SubscriptionQuotaSnapshot] {
        let activeSources = enabledSources.filter {
            $0.enabled && !$0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeSources.isEmpty, !cached.isEmpty else { return [] }

        let cachedByID = Dictionary(
            cached.map { ($0.sourceID, $0) },
            uniquingKeysWith: { first, second in
                second.fetchedAt >= first.fetchedAt ? second : first
            }
        )

        return activeSources.compactMap { source in
            guard let record = cachedByID[source.id] else { return nil }
            let trimmedName = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedName.isEmpty ? L10n.t("sub.default_source_name") : source.name
            return SubscriptionQuotaSnapshot(
                sourceID: source.id,
                sourceName: displayName,
                state: .available(record.quota),
                fetchedAt: record.fetchedAt
            )
        }
    }

    /// Merges newly fetched snapshots with previously valid ones:
    /// - Sources that succeeded (`quota != nil`) use the fresh value.
    /// - Sources that failed (`quota == nil`) retain the previous valid snapshot if one exists, preventing blank bars.
    /// - `hadAnySuccess` is `true` iff at least one fresh snapshot has a non-nil `quota`.
    public static func mergeFetchedSnapshots(
        fresh: [SubscriptionQuotaSnapshot],
        previous: [SubscriptionQuotaSnapshot]
    ) -> (merged: [SubscriptionQuotaSnapshot], hadAnySuccess: Bool) {
        let hadAnySuccess = fresh.contains { $0.quota != nil }
        let previousValidByID = Dictionary(
            previous.compactMap { snapshot -> (String, SubscriptionQuotaSnapshot)? in
                guard snapshot.quota != nil else { return nil }
                return (snapshot.sourceID, snapshot)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let merged = fresh.map { item -> SubscriptionQuotaSnapshot in
            if item.quota != nil {
                return item
            }
            if let prev = previousValidByID[item.sourceID] {
                return SubscriptionQuotaSnapshot(
                    sourceID: prev.sourceID,
                    sourceName: item.sourceName,
                    state: prev.state,
                    fetchedAt: prev.fetchedAt
                )
            }
            return item
        }
        return (merged: merged, hadAnySuccess: hadAnySuccess)
    }

    /// Determines whether background auto-refresh should fire:
    /// - Never fires when no enabled sources exist or when `frequency == .manual` (`restore_cache_only`).
    /// - Respects a short cooldown (`failureCooldownSeconds`, default 60s) after a failed attempt.
    /// - Triggers when any enabled source lacks valid quota data, when the app version changed since the last
    ///   successful refresh, or when the configured refresh interval has elapsed.
    public static func shouldAutoRefresh(
        frequency: SubscriptionRefreshFrequency,
        lastFetched: Date?,
        currentAppVersion: String?,
        lastRefreshedAppVersion: String?,
        enabledSourceIDs: [String],
        currentSnapshots: [SubscriptionQuotaSnapshot],
        lastFailedAttempt: Date?,
        failureCooldownSeconds: TimeInterval = 60,
        now: Date = Date()
    ) -> Bool {
        guard !enabledSourceIDs.isEmpty else { return false }
        guard frequency != .manual else { return false }

        if let lastFailedAttempt {
            let elapsed = now.timeIntervalSince(lastFailedAttempt)
            if elapsed >= 0 && elapsed < failureCooldownSeconds {
                return false
            }
        }

        let validSnapshotIDs = Set(
            currentSnapshots.compactMap { $0.quota != nil ? $0.sourceID : nil }
        )
        if enabledSourceIDs.contains(where: { !validSnapshotIDs.contains($0) }) {
            return true
        }

        if let current = currentAppVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !current.isEmpty,
           current != lastRefreshedAppVersion {
            return true
        }

        return shouldRefresh(frequency: frequency, lastFetched: lastFetched, now: now)
    }

    public static func validateSubscriptionURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Parses standard `Subscription-Userinfo` header:
    /// e.g. `upload=12345; download=67890; total=107374182400; expire=1798761600`
    public static func parseUserinfoHeader(_ raw: String, now: Date = Date()) -> SubscriptionQuotaInfo? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var values: [String: String] = [:]
        for part in trimmed.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                values[key] = val
            }
        }

        guard let totalRaw = values["total"], let total = parseByteValue(totalRaw), total > 0 else {
            return nil
        }
        let upload = values["upload"].flatMap(parseByteValue) ?? 0
        let download = values["download"].flatMap(parseByteValue) ?? 0
        let expire = values["expire"].flatMap(parseTimestampValue)

        return SubscriptionQuotaInfo(
            uploadBytes: upload,
            downloadBytes: download,
            totalBytes: total,
            expireTimestamp: expire,
            source: .headerUserinfo,
            fetchedAt: now
        )
    }

    /// Parses common JSON fallback quota schemas (top-level or nested under `data` / `subscription`):
    /// - `{ "upload": ..., "download": ..., "total": ..., "expire": ... }`
    /// - `{ "used": ..., "total": ..., "expire": ... }`
    /// - `{ "u": ..., "d": ..., "transfer_enable": ..., "expired_at": ... }`
    public static func parseJSONFallback(_ data: Data, now: Date = Date()) -> SubscriptionQuotaInfo? {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var candidates: [[String: Any]] = [json]
        if let nestedData = json["data"] as? [String: Any] {
            candidates.append(nestedData)
        }
        if let nestedSub = json["subscription"] as? [String: Any] {
            candidates.append(nestedSub)
        }

        for dict in candidates {
            guard let total = extractByteField(dict, keys: ["total", "total_bytes", "transfer_enable", "traffic_total"]),
                  total > 0 else {
                continue
            }

            let upload: UInt64
            let download: UInt64
            if let u = extractByteField(dict, keys: ["upload", "upload_bytes", "u"]),
               let d = extractByteField(dict, keys: ["download", "download_bytes", "d"]) {
                upload = u
                download = d
            } else if let used = extractByteField(dict, keys: ["used", "used_bytes", "traffic_used"]) {
                upload = 0
                download = used
            } else if let u = extractByteField(dict, keys: ["upload", "upload_bytes", "u"]) {
                upload = u
                download = 0
            } else if let d = extractByteField(dict, keys: ["download", "download_bytes", "d"]) {
                upload = 0
                download = d
            } else {
                continue
            }

            let expire = extractTimestampField(dict, keys: ["expire", "expired_at", "expire_at", "expire_time"])
            return SubscriptionQuotaInfo(
                uploadBytes: upload,
                downloadBytes: download,
                totalBytes: total,
                expireTimestamp: expire,
                source: .jsonBody,
                fetchedAt: now
            )
        }
        return nil
    }

    /// Concurrently fetches traffic quota for all enabled sources, preserving original source order.
    /// Uses HEAD-first zero-body inspection and NEVER logs, caches, or persists raw response bodies.
    public func fetchQuotas(
        sources: [SubscriptionSourceConfig],
        bearerToken: String? = nil
    ) async -> [SubscriptionQuotaSnapshot] {
        let enabledSources = sources.filter {
            $0.enabled && !$0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !enabledSources.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, SubscriptionQuotaSnapshot).self, returning: [SubscriptionQuotaSnapshot].self) { group in
            for (index, source) in enabledSources.enumerated() {
                group.addTask {
                    let state = await self.fetchQuota(urlString: source.urlString, bearerToken: bearerToken)
                    let snapshot = SubscriptionQuotaSnapshot(
                        sourceID: source.id,
                        sourceName: source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.t("sub.default_source_name") : source.name,
                        state: state,
                        fetchedAt: Date()
                    )
                    return (index, snapshot)
                }
            }

            var indexedResults: [(Int, SubscriptionQuotaSnapshot)] = []
            indexedResults.reserveCapacity(enabledSources.count)
            for await item in group {
                indexedResults.append(item)
            }
            return indexedResults.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    public func fetchQuota(urlString: String, bearerToken: String? = nil) async -> SubscriptionQuotaState {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .unconfigured
        }
        guard let url = Self.validateSubscriptionURL(trimmed) else {
            return .failed(L10n.t("sub_error.invalid_url"))
        }

        // Step 1: Try lightweight HEAD request first to read `Subscription-Userinfo` without downloading payload.
        do {
            let headReq = makeRequest(url: url, method: "HEAD", bearerToken: bearerToken)
            let (_, headResp) = try await session.data(for: headReq)
            if let http = headResp as? HTTPURLResponse {
                if let userinfo = headerValue(named: "Subscription-Userinfo", in: http),
                   let parsed = Self.parseUserinfoHeader(userinfo) {
                    return .available(parsed)
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return .failed(L10n.f("sub_error.auth_failed", http.statusCode))
                }
            }
        } catch {
            // Fall through to GET in case the server resets HEAD connections.
        }

        // Step 2: GET request to inspect response header or JSON fallback body.
        do {
            let getReq = makeRequest(url: url, method: "GET", bearerToken: bearerToken)
            let (data, getResp) = try await session.data(for: getReq)
            guard let http = getResp as? HTTPURLResponse else {
                return .failed(L10n.t("sub_error.invalid_http_response"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failed(L10n.f("sub_error.http_status", http.statusCode))
            }
            if let userinfo = headerValue(named: "Subscription-Userinfo", in: http),
               let parsed = Self.parseUserinfoHeader(userinfo) {
                return .available(parsed)
            }
            if let parsedJSON = Self.parseJSONFallback(data) {
                return .available(parsedJSON)
            }
            return .unavailable(L10n.t("sub_error.no_quota_header"))
        } catch {
            return .failed(L10n.f("sub_error.fetch_failed", error.localizedDescription))
        }
    }

    private func makeRequest(url: URL, method: String, bearerToken: String?) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 10
        req.setValue("SingBoxMenuBar/0.3.0", forHTTPHeaderField: "User-Agent")
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func headerValue(named name: String, in response: HTTPURLResponse) -> String? {
        for (k, v) in response.allHeaderFields {
            if let keyStr = k as? String, keyStr.caseInsensitiveCompare(name) == .orderedSame {
                return v as? String ?? "\(v)"
            }
        }
        return nil
    }

    private static func parseByteValue(_ raw: String) -> UInt64? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u64 = UInt64(cleaned) {
            return u64
        }
        if let dbl = Double(cleaned), dbl.isFinite, dbl >= 0, dbl < Double(UInt64.max) {
            return UInt64(dbl)
        }
        return nil
    }

    private static func parseTimestampValue(_ raw: String) -> TimeInterval? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ts = Double(cleaned), ts.isFinite, ts > 0 else {
            return nil
        }
        // Normalize millisecond epochs (e.g. 1798761600000) to seconds.
        return ts > 10_000_000_000 ? ts / 1000.0 : ts
    }

    private static func extractByteField(_ dict: [String: Any], keys: [String]) -> UInt64? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let str = raw as? String, let parsed = parseByteValue(str) {
                return parsed
            }
            if let num = raw as? NSNumber {
                // Reject booleans bridged as NSNumber.
                if CFGetTypeID(num) == CFBooleanGetTypeID() { continue }
                let dbl = num.doubleValue
                if dbl.isFinite && dbl >= 0 {
                    return UInt64(dbl)
                }
            }
        }
        return nil
    }

    private static func extractTimestampField(_ dict: [String: Any], keys: [String]) -> TimeInterval? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let str = raw as? String {
                if let ts = parseTimestampValue(str) {
                    return ts
                }
                if let isoDate = ISO8601DateFormatter().date(from: str) {
                    return isoDate.timeIntervalSince1970
                }
            }
            if let num = raw as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() { continue }
                let ts = num.doubleValue
                if ts.isFinite && ts > 0 {
                    return ts > 10_000_000_000 ? ts / 1000.0 : ts
                }
            }
        }
        return nil
    }
}
