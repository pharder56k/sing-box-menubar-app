import Foundation

public enum UpdateCheckFrequency: String, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .daily: return L10n.t("update_freq.daily")
        case .weekly: return L10n.t("update_freq.weekly")
        case .manual: return L10n.t("update_freq.manual")
        }
    }

    public var intervalSeconds: TimeInterval? {
        switch self {
        case .daily: return 24 * 60 * 60
        case .weekly: return 7 * 24 * 60 * 60
        case .manual: return nil
        }
    }
}

public struct SemanticVersion: Comparable, Equatable, Hashable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public var isPrerelease: Bool {
        prerelease != nil
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(parsing raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip build metadata (+...)
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }
        let mainAndPre = cleaned.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let mainPart = mainAndPre.first else { return nil }
        let nums = mainPart.split(separator: ".")
        guard nums.count >= 2 && nums.count <= 3,
              let maj = Int(nums[0]),
              let min = Int(nums[1]) else {
            return nil
        }
        let pat: Int
        if nums.count == 3 {
            guard let parsedPatch = Int(nums[2]) else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }
        let pre: String? = mainAndPre.count > 1 && !mainAndPre[1].isEmpty ? String(mainAndPre[1]) : nil
        self.init(major: maj, minor: min, patch: pat, prerelease: pre)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (.some, nil):
            // Prerelease is lower precedence than the corresponding stable release.
            return true
        case (nil, .some):
            return false
        case (.some(let lPre), .some(let rPre)):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".")
        let rParts = rhs.split(separator: ".")
        let count = min(lParts.count, rParts.count)
        for i in 0..<count {
            if lParts[i] == rParts[i] { continue }
            if let lNum = Int(lParts[i]), let rNum = Int(rParts[i]) {
                return lNum < rNum
            }
            return lParts[i] < rParts[i]
        }
        return lParts.count < rParts.count
    }
}

public struct CoreReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let htmlURL: URL
    public let publishedAt: Date?
    public let releaseNotes: String

    public init(tagName: String, version: SemanticVersion, htmlURL: URL, publishedAt: Date?, releaseNotes: String) {
        self.tagName = tagName
        self.version = version
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
    }
}

public struct CoreUpdateCheckResult: Equatable, Sendable {
    public let currentVersion: String
    public let latestRelease: CoreReleaseInfo
    public let hasUpdate: Bool

    public init(currentVersion: String, latestRelease: CoreReleaseInfo, hasUpdate: Bool) {
        self.currentVersion = currentVersion
        self.latestRelease = latestRelease
        self.hasUpdate = hasUpdate
    }
}

public enum CoreUpdateError: Error, LocalizedError, Sendable {
    case httpStatus(Int)
    case invalidReleasePayload

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return L10n.f("update_error.github_http", code)
        case .invalidReleasePayload:
            return L10n.t("update_error.github_invalid_payload")
        }
    }
}

public final class CoreUpdateChecker: @unchecked Sendable {
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/SagerNet/sing-box/releases/latest")!

    private let session: URLSession
    private let endpoint: URL

    public init(session: URLSession = .shared, endpoint: URL = CoreUpdateChecker.latestReleaseEndpoint) {
        self.session = session
        self.endpoint = endpoint
    }

    public static func shouldCheck(
        frequency: UpdateCheckFrequency,
        lastChecked: Date?,
        now: Date = Date()
    ) -> Bool {
        guard let interval = frequency.intervalSeconds else {
            return false
        }
        guard let lastChecked else {
            return true
        }
        return now.timeIntervalSince(lastChecked) >= interval
    }

    public static func isNewer(latestVersion: String, than currentVersion: String) -> Bool {
        guard let latest = SemanticVersion(parsing: latestVersion),
              let current = SemanticVersion(parsing: currentVersion) else {
            return false
        }
        return latest > current
    }

    public func checkLatestRelease(currentVersion: String) async throws -> CoreUpdateCheckResult {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("sing-box-menubar-app/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CoreUpdateError.invalidReleasePayload
        }
        guard (200...299).contains(http.statusCode) else {
            throw CoreUpdateError.httpStatus(http.statusCode)
        }

        let payload = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        guard let parsedVersion = SemanticVersion(parsing: payload.tagName),
              let url = URL(string: payload.htmlURL) else {
            throw CoreUpdateError.invalidReleasePayload
        }

        let iso = ISO8601DateFormatter()
        let publishedDate = payload.publishedAt.flatMap { iso.date(from: $0) }
        let release = CoreReleaseInfo(
            tagName: payload.tagName,
            version: parsedVersion,
            htmlURL: url,
            publishedAt: publishedDate,
            releaseNotes: payload.body ?? ""
        )

        let hasUpdate = Self.isNewer(latestVersion: payload.tagName, than: currentVersion)
        return CoreUpdateCheckResult(currentVersion: currentVersion, latestRelease: release, hasUpdate: hasUpdate)
    }
}

private struct GitHubReleaseDTO: Decodable {
    let tagName: String
    let htmlURL: String
    let publishedAt: String?
    let body: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case body
    }
}
