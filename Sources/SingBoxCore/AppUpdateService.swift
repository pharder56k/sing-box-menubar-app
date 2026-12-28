import CryptoKit
import Foundation

/// Lightweight immutable metadata describing the latest stable application release available on GitHub.
public struct AppUpdateInfo: Equatable, Sendable {
    /// Normalized semantic version without the `v` prefix, e.g. `0.5.0`.
    public let version: String
    public let tagName: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let dmgAssetURL: URL
    public let dmgAssetName: String
    public let dmgSizeBytes: Int64
    /// Optional URL of a standalone `<name>.dmg.sha256` asset.
    public let sha256AssetURL: URL?
    /// Optional `sha256:...` digest published by the GitHub API for the DMG asset.
    public let dmgDigestSHA256: String?

    public init(
        version: String,
        tagName: String,
        title: String,
        notes: String,
        htmlURL: URL,
        publishedAt: Date?,
        dmgAssetURL: URL,
        dmgAssetName: String,
        dmgSizeBytes: Int64,
        sha256AssetURL: URL? = nil,
        dmgDigestSHA256: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.dmgAssetURL = dmgAssetURL
        self.dmgAssetName = dmgAssetName
        self.dmgSizeBytes = dmgSizeBytes
        self.sha256AssetURL = sha256AssetURL
        self.dmgDigestSHA256 = dmgDigestSHA256
    }
}

public enum AppUpdateProgress: Equatable, Sendable {
    case downloading(progress: Double)
    case verifying
    case staging

    public var displayText: String {
        switch self {
        case .downloading(let progress):
            let percent = Int(round(min(1.0, max(0.0, progress)) * 100.0))
            return L10n.f("update_progress.downloading", percent)
        case .verifying:
            return L10n.t("update_progress.verifying")
        case .staging:
            return L10n.t("update_progress.staging")
        }
    }
}

public enum AppUpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case failed

    public var isChecking: Bool {
        if case .checking = self { return true }
        return false
    }
}

public struct AppUpdateCheckResult: Equatable, Sendable {
    public let currentVersion: String
    public let latest: AppUpdateInfo?
    public let hasUpdate: Bool

    public init(currentVersion: String, latest: AppUpdateInfo?, hasUpdate: Bool) {
        self.currentVersion = currentVersion
        self.latest = latest
        self.hasUpdate = hasUpdate
    }
}

public enum AppUpdateError: Error, LocalizedError, Equatable, Sendable {
    case httpStatus(Int)
    case invalidPayload
    case invalidVersion(String)
    case releaseUnavailable
    case dmgAssetNotFound
    case sha256AssetNotFound
    case checksumUnavailable
    case checksumMismatch(expected: String, actual: String)
    case insecureURL(String)
    case downloadFailed(String)
    case mountFailed(String)
    case detachFailed(String)
    case appBundleNotFound(String)
    case bundleIdentifierMismatch(String)
    case bundleVersionMismatch(expected: String, actual: String)
    case codesignFailed(String)
    case stagingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return L10n.f("update_error.github_http", code)
        case .invalidPayload:
            return L10n.t("update_error.github_invalid_payload")
        case .invalidVersion(let raw):
            return L10n.f("update_error.invalid_version", raw)
        case .releaseUnavailable:
            return L10n.t("update_error.release_unavailable")
        case .dmgAssetNotFound:
            return L10n.t("update_error.dmg_not_found")
        case .sha256AssetNotFound:
            return L10n.t("update_error.sha256_not_found")
        case .checksumUnavailable:
            return L10n.t("update_error.checksum_unavailable")
        case .checksumMismatch(let expected, let actual):
            return L10n.f("update_error.checksum_mismatch", String(expected.prefix(12)), String(actual.prefix(12)))
        case .insecureURL(let raw):
            return L10n.f("update_error.insecure_url", raw)
        case .downloadFailed(let reason):
            return L10n.f("update_error.download_failed", reason)
        case .mountFailed(let reason):
            return L10n.f("update_error.mount_failed", reason)
        case .detachFailed(let reason):
            return L10n.f("update_error.detach_failed", reason)
        case .appBundleNotFound(let mountPoint):
            return L10n.f("update_error.app_bundle_not_found", mountPoint)
        case .bundleIdentifierMismatch(let actual):
            return L10n.f("update_error.bundle_id_mismatch", actual)
        case .bundleVersionMismatch(let expected, let actual):
            return L10n.f("update_error.bundle_version_mismatch", expected, actual)
        case .codesignFailed(let detail):
            return L10n.f("update_error.codesign_failed", detail)
        case .stagingFailed(let reason):
            return L10n.f("update_error.staging_failed", reason)
        }
    }
}

/// Pure-data release payload used by the parser so unit tests can assert asset selection
/// without exercising any networking.
struct AppUpdateReleasePayload: Equatable, Sendable {
    let tagName: String
    let title: String
    let notes: String
    let htmlURL: URL
    let publishedAt: Date?
    let dmgAssetName: String
    let dmgAssetURL: URL
    let dmgSizeBytes: Int64
    let dmgDigestSHA256: String?
    let sha256AssetURL: URL?
}

/// Zero-dependency GitHub Releases client for the public SingBoxMenuBar repository.
/// Check path uses the `releases/latest` endpoint; download+verify+stage mounts the DMG,
/// re-verifies bundle identity/version/code signature, then stages into `Updates/Staged/`.
public final class AppUpdateService: @unchecked Sendable {
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/pharder56k/sing-box-menubar-app/releases/latest")!
    public static let bundleIdentifier = "com.harder.sing-box-menubar"

    private let session: URLSession
    private let endpoint: URL
    private let fileManager: FileManager

    public init(
        session: URLSession = .shared,
        endpoint: URL = AppUpdateService.latestReleaseEndpoint,
        fileManager: FileManager = .default
    ) {
        self.session = session
        self.endpoint = endpoint
        self.fileManager = fileManager
    }

    // MARK: - Directories

    public static func applicationSupportDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SingBoxMenuBar", isDirectory: true)
    }

    public static func updatesDirectory(fileManager: FileManager = .default) -> URL {
        applicationSupportDirectory(fileManager: fileManager).appendingPathComponent("Updates", isDirectory: true)
    }

    public static func stagingDirectory(fileManager: FileManager = .default) -> URL {
        updatesDirectory(fileManager: fileManager).appendingPathComponent("Staged", isDirectory: true)
    }

    /// Per-update staging location: `Staged/<version>-<uuid>/SingBoxMenuBar.app`.
    ///
    /// A unique sub-directory per attempt is load-bearing, not cosmetic: the long-running
    /// `SingBoxHelper` daemon historically read the staged bundle through `Bundle(path:)`,
    /// which caches `Info.plist` per path for the lifetime of the process. Reusing the flat
    /// `Staged/SingBoxMenuBar.app` path on a second update therefore made the helper report
    /// the *previous* version ("暂存应用版本不符（期望 0.4.2，实际 0.4.1）") even though the
    /// staged app on disk was correct. A fresh path per update sidesteps any such cache in
    /// already-installed helpers (0.4.0/0.4.2), while the new helper additionally reads the
    /// plist directly (see `bundleInfo(atAppURL:)` in HelperDaemonEngine). The helper's
    /// path validation only requires the app to live somewhere under `Updates/Staged/`
    /// with the `SingBoxMenuBar.app` name, so this layout is accepted by old and new helpers.
    public static func stagedAppURL(
        stagingDirectory: URL,
        version: String,
        uuidString: String = UUID().uuidString
    ) -> URL {
        let sanitizedVersion = version.map { char -> Character in
            char.isLetter || char.isNumber || char == "." || char == "-" ? char : "-"
        }
        let sessionName = String(sanitizedVersion) + "-" + uuidString
        return stagingDirectory
            .appendingPathComponent(sessionName, isDirectory: true)
            .appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
    }

    /// Reads a bundle's identity/versions by parsing `Contents/Info.plist` directly.
    ///
    /// Deliberately avoids `Bundle(path:)`: Foundation caches a bundle's info dictionary
    /// by path inside the process, so a long-lived process (the helper daemon, or the app
    /// across a re-staged path) can keep returning stale values after the files on disk
    /// were replaced. `PropertyListSerialization` always reflects current disk content.
    /// Returns nil when the plist is missing/unparseable or has no bundle identifier.
    public static func readBundleInfo(
        atAppURL appURL: URL,
        fileManager: FileManager = .default
    ) -> (identifier: String, shortVersion: String, buildVersion: String)? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = raw as? [String: Any],
              let identifier = dict["CFBundleIdentifier"] as? String, !identifier.isEmpty else {
            return nil
        }
        _ = fileManager
        return (
            identifier,
            dict["CFBundleShortVersionString"] as? String ?? "",
            dict["CFBundleVersion"] as? String ?? ""
        )
    }

    /// Best-effort removal of a completed/failed staging session directory.
    /// Only removes `Staged/<session>/` directories (never the flat legacy
    /// `Staged/SingBoxMenuBar.app`, which the manual-install fallback may still present).
    public static func removeStagedSession(at stagedAppURL: URL, fileManager: FileManager = .default) {
        let sessionDir = stagedAppURL.deletingLastPathComponent()
        let sessionName = sessionDir.lastPathComponent
        guard sessionName != "Staged", stagedAppURL.lastPathComponent == "SingBoxMenuBar.app" else { return }
        try? fileManager.removeItem(at: sessionDir)
    }

    /// Removes stale update leftovers so they do not accumulate forever:
    /// - temporary DMG downloads left at the `Updates/` root (crashed/killed attempts),
    /// - staged apps/sessions whose version is not newer than the running app
    ///   (leftover from a completed install, e.g. the old flat `Staged/SingBoxMenuBar.app`),
    /// - unreadable staged entries older than 7 days.
    /// A staged app *newer* than the running app is kept: it may be the manual-install
    /// fallback payload awaiting the user's drag-install.
    public static func cleanupStaleUpdates(
        updatesDirectory: URL,
        currentVersion: String,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) {
        guard let topLevel = try? fileManager.contentsOfDirectory(
            at: updatesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Temp DMGs at the root are only ever intermediate download artifacts.
        for url in topLevel where url.pathExtension.lowercased() == "dmg" {
            try? fileManager.removeItem(at: url)
        }

        let stagedDir = updatesDirectory.appendingPathComponent("Staged", isDirectory: true)
        guard let stagedEntries = try? fileManager.contentsOfDirectory(
            at: stagedDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let staleAgeCutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        for entry in stagedEntries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else { continue }

            // A staged entry is either a session dir holding SingBoxMenuBar.app,
            // or the legacy flat SingBoxMenuBar.app itself.
            let candidateApp = entry.lastPathComponent == "SingBoxMenuBar.app"
                ? entry
                : entry.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
            let info = readBundleInfo(atAppURL: candidateApp, fileManager: fileManager)
            if let info, !info.shortVersion.isEmpty {
                if let current = try? parseVersion(currentVersion),
                   let staged = try? parseVersion(info.shortVersion),
                   staged <= current {
                    try? fileManager.removeItem(at: entry)
                }
                continue
            }
            // Unreadable version: only reclaim once clearly stale.
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            if let modified, modified < staleAgeCutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    /// Convenience wrapper using the real `Updates/` directory.
    public static func cleanupStaleUpdates(currentVersion: String, fileManager: FileManager = .default) {
        cleanupStaleUpdates(
            updatesDirectory: updatesDirectory(fileManager: fileManager),
            currentVersion: currentVersion,
            fileManager: fileManager
        )
    }

    // MARK: - Pure parsing / comparison helpers

    /// Strictly parses `1.2.3` (optional `v`/`V` prefix) into a 3-component `SemanticVersion`.
    /// Rejects non-numeric components, missing patch, and extra components.
    public static func parseVersion(_ raw: String) throws -> SemanticVersion {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }
        let mainAndPre = cleaned.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let nums = mainAndPre[0].split(separator: ".", omittingEmptySubsequences: false)
        guard nums.count == 3,
              let major = Int(nums[0]),
              let minor = Int(nums[1]),
              let patch = Int(nums[2]) else {
            throw AppUpdateError.invalidVersion(raw)
        }
        let prerelease = mainAndPre.count > 1 && !mainAndPre[1].isEmpty ? String(mainAndPre[1]) : nil
        return SemanticVersion(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    public static func isNewer(latestVersion: String, than currentVersion: String) throws -> Bool {
        let latest = try parseVersion(latestVersion)
        let current = try parseVersion(currentVersion)
        return latest > current
    }

    /// Extracts the SHA256 hex digest for `dmgAssetName` from a `.dmg.sha256` file body.
    /// Accepts `<hex>  <filename>` and bare-hex lines (exact single-asset checksum file).
    public static func extractSHA256(fromChecksumText text: String, dmgAssetName: String) throws -> String {
        guard let hex = GitHubCoreReleaseFetcher.extractSHA256(
            forAssetName: dmgAssetName,
            fromChecksumText: text,
            allowSingleTokenHash: true
        ) else {
            throw AppUpdateError.checksumUnavailable
        }
        return hex
    }

    public static func sha256Hex(of data: Data) -> String {
        GitHubCoreReleaseFetcher.sha256Hex(of: data)
    }

    // MARK: - Release JSON parsing

    static func decodeReleasePayload(from data: Data) throws -> AppUpdateReleasePayload {
        let dto: GitHubAppReleaseDTO
        do {
            dto = try JSONDecoder().decode(GitHubAppReleaseDTO.self, from: data)
        } catch {
            throw AppUpdateError.invalidPayload
        }

        guard !dto.draft, !dto.prerelease else {
            throw AppUpdateError.releaseUnavailable
        }

        // DMG asset: any asset ending in `.dmg` that is NOT itself a `.dmg.sha256` checksum file.
        guard let dmg = dto.assets.first(where: { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(".dmg") && !lower.hasSuffix(".dmg.sha256") && !lower.hasSuffix(".dmg.sha256sum")
        }), let dmgURL = URL(string: dmg.browserDownloadURL) else {
            throw AppUpdateError.dmgAssetNotFound
        }

        // SHA256 asset: prefer exact `<dmg>.sha256` / `<dmg>.sha256sum`, then any `.dmg.sha256`.
        let sha256Asset = dto.assets.first(where: { asset in
            let lower = asset.name.lowercased()
            return lower == "\(dmg.name.lowercased()).sha256" || lower == "\(dmg.name.lowercased()).sha256sum"
        }) ?? dto.assets.first(where: { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(".dmg.sha256") || lower.hasSuffix(".dmg.sha256sum")
        })

        let iso = ISO8601DateFormatter()
        let publishedAt = dto.publishedAt.flatMap { iso.date(from: $0) }
        _ = try parseVersion(dto.tagName)
        let digest = Self.normalizeDigest(dto.assets.first(where: { $0.name == dmg.name })?.digest)

        return AppUpdateReleasePayload(
            tagName: dto.tagName,
            title: (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
                ? dto.tagName
                : (dto.name ?? dto.tagName),
            notes: dto.body ?? "",
            htmlURL: URL(string: dto.htmlURL) ?? AppUpdateService.latestReleaseEndpoint,
            publishedAt: publishedAt,
            dmgAssetName: dmg.name,
            dmgAssetURL: dmgURL,
            dmgSizeBytes: dmg.size,
            dmgDigestSHA256: digest,
            sha256AssetURL: sha256Asset.flatMap { URL(string: $0.browserDownloadURL) }
        )
    }

    static func makeAppUpdateInfo(from payload: AppUpdateReleasePayload) throws -> AppUpdateInfo {
        let version = try parseVersion(payload.tagName).description
        return AppUpdateInfo(
            version: version,
            tagName: payload.tagName,
            title: payload.title,
            notes: payload.notes,
            htmlURL: payload.htmlURL,
            publishedAt: payload.publishedAt,
            dmgAssetURL: payload.dmgAssetURL,
            dmgAssetName: payload.dmgAssetName,
            dmgSizeBytes: payload.dmgSizeBytes,
            sha256AssetURL: payload.sha256AssetURL,
            dmgDigestSHA256: payload.dmgDigestSHA256
        )
    }

    private static func normalizeDigest(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.lowercased().hasPrefix("sha256:")
            ? String(raw.dropFirst("sha256:".count))
            : raw
        return GitHubCoreReleaseFetcher.isValidSHA256Hex(cleaned) ? cleaned.lowercased() : nil
    }

    // MARK: - Check

    public func checkLatestRelease(currentVersion: String) async throws -> AppUpdateCheckResult {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("sing-box-menubar-app/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidPayload
        }
        guard (200...299).contains(http.statusCode) else {
            throw AppUpdateError.httpStatus(http.statusCode)
        }

        let payload = try Self.decodeReleasePayload(from: data)
        let info = try Self.makeAppUpdateInfo(from: payload)
        let hasUpdate = try Self.isNewer(latestVersion: info.version, than: currentVersion)
        return AppUpdateCheckResult(currentVersion: currentVersion, latest: info, hasUpdate: hasUpdate)
    }

    // MARK: - Download + Verify + Stage

    public func downloadAndStage(
        info: AppUpdateInfo,
        progress: (@Sendable (AppUpdateProgress) -> Void)? = nil
    ) async throws -> URL {
        let fm = fileManager
        let updatesDir = Self.updatesDirectory(fileManager: fm)
        let stagedDir = Self.stagingDirectory(fileManager: fm)
        try fm.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        try setSecurePermissions(updatesDir, mode: 0o700)
        try setSecurePermissions(stagedDir, mode: 0o700)

        // 1. Resolve expected SHA256.
        var expectedSHA256: String?
        if let sha256AssetURL = info.sha256AssetURL {
            let textData = try await downloadData(from: sha256AssetURL, accept: "text/plain")
            if let text = String(data: textData, encoding: .utf8) {
                expectedSHA256 = try Self.extractSHA256(fromChecksumText: text, dmgAssetName: info.dmgAssetName)
            }
        }
        if expectedSHA256 == nil, let digest = info.dmgDigestSHA256 {
            expectedSHA256 = digest
        }
        guard let expectedSHA256 else {
            throw AppUpdateError.checksumUnavailable
        }

        // 2. Download DMG with progress.
        let stagedApp = Self.stagedAppURL(stagingDirectory: stagedDir, version: info.version)
        let downloadURL = info.dmgAssetURL
        guard downloadURL.scheme?.lowercased() == "https" else {
            throw AppUpdateError.insecureURL(downloadURL.absoluteString)
        }
        let sessionDir = stagedApp.deletingLastPathComponent()
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try setSecurePermissions(sessionDir, mode: 0o700)
        let dmgFile = sessionDir.appendingPathComponent("release.dmg")
        try? fm.removeItem(at: dmgFile)

        let dmgData: Data
        do {
            dmgData = try await downloadData(
                from: downloadURL,
                accept: "application/octet-stream",
                onProgress: { fraction in
                    progress?(.downloading(progress: fraction))
                }
            )
        } catch {
            throw AppUpdateError.downloadFailed(error.localizedDescription)
        }

        // Keep the independently verified original DMG for the privileged helper.
        // The helper repeats verification against the fixed official Release API.
        // 3. Verify SHA256 before touching anything else.
        progress?(.verifying)
        let actualSHA256 = Self.sha256Hex(of: dmgData)
        guard actualSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            throw AppUpdateError.checksumMismatch(expected: expectedSHA256, actual: actualSHA256)
        }
        try dmgData.write(to: dmgFile, options: [.atomic])

        // 4. Mount the DMG read-only at a unique temp mountpoint; always detach
        //    (and remove the mountpoint dir) on the way out, success or failure.
        let mountPoint = try mountDMG(at: dmgFile)
        defer {
            try? detachDMG(mountPoint)
            try? fm.removeItem(at: mountPoint)
        }

        // 5. Locate and verify the top-level .app inside the mount point.
        let appURL = try locateAndVerifyApp(in: mountPoint, expectedVersion: info.version)

        // 6. Stage via ditto into a unique per-attempt session directory
        //    (Staged/<version>-<uuid>/SingBoxMenuBar.app). Never reuse a previous
        //    attempt's path: long-lived processes may cache bundle info by path.
        //    The freshly created session dir guarantees the destination does not
        //    exist yet, so ditto cannot produce a nested SingBoxMenuBar.app/SingBoxMenuBar.app.
        progress?(.staging)
        do {
            try fm.createDirectory(at: stagedApp.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copyApp(from: appURL, to: stagedApp)
            // Re-verify what actually landed on disk (direct plist parse, no Bundle cache).
            guard let stagedInfo = Self.readBundleInfo(atAppURL: stagedApp, fileManager: fm),
                  stagedInfo.identifier == Self.bundleIdentifier else {
                throw AppUpdateError.bundleIdentifierMismatch(
                    Self.readBundleInfo(atAppURL: stagedApp, fileManager: fm)?.identifier ?? L10n.t("common.missing_paren")
                )
            }
            guard stagedInfo.shortVersion == info.version else {
                throw AppUpdateError.bundleVersionMismatch(expected: info.version, actual: stagedInfo.shortVersion)
            }
        } catch let error as AppUpdateError {
            Self.removeStagedSession(at: stagedApp, fileManager: fm)
            throw error
        } catch {
            Self.removeStagedSession(at: stagedApp, fileManager: fm)
            throw AppUpdateError.stagingFailed(error.localizedDescription)
        }
        // Best-effort removal of quarantine xattr so the staged app never shows a Gatekeeper prompt.
        _ = try? ProcessRunner.run(executable: "/usr/bin/xattr", arguments: ["-cr", stagedApp.path])

        return stagedApp
    }

    public func stagedDMGURL(for stagedAppURL: URL) -> URL {
        stagedAppURL.deletingLastPathComponent().appendingPathComponent("release.dmg")
    }

    // MARK: - Mounting / bundle verification helpers

    private func mountDMG(at dmgURL: URL) throws -> URL {
        let fm = fileManager
        let mountPoint = fm.temporaryDirectory
            .appendingPathComponent("sb-dmg-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let result = try ProcessRunner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountPoint.path]
        )
        guard result.exitCode == 0 else {
            try? fm.removeItem(at: mountPoint)
            throw AppUpdateError.mountFailed(result.truncatedCombinedOutput())
        }
        return mountPoint
    }

    private func detachDMG(_ mountPoint: URL) throws {
        let result = try ProcessRunner.run(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint.path])
        if result.exitCode != 0 {
            throw AppUpdateError.detachFailed(result.truncatedCombinedOutput())
        }
    }

    private func locateAndVerifyApp(in mountPoint: URL, expectedVersion: String) throws -> URL {
        let fm = fileManager
        let contents = try? fm.contentsOfDirectory(
            at: mountPoint,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let appURL = contents?.first(where: { $0.pathExtension.lowercased() == "app" })
        guard let appURL else {
            throw AppUpdateError.appBundleNotFound(mountPoint.path)
        }

        // Parse Info.plist directly: Bundle(path:) caches info dictionaries by path
        // for the lifetime of the process and can report a previous version after
        // the bundle contents were replaced at the same path.
        guard let info = Self.readBundleInfo(atAppURL: appURL, fileManager: fm) else {
            throw AppUpdateError.bundleIdentifierMismatch(L10n.t("common.missing_paren"))
        }
        guard info.identifier == Self.bundleIdentifier else {
            throw AppUpdateError.bundleIdentifierMismatch(info.identifier)
        }

        let actualVersion = !info.shortVersion.isEmpty ? info.shortVersion : info.buildVersion
        guard actualVersion == expectedVersion else {
            throw AppUpdateError.bundleVersionMismatch(expected: expectedVersion, actual: actualVersion)
        }

        let codesign = try ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "--verbose=2", appURL.path]
        )
        guard codesign.exitCode == 0 else {
            throw AppUpdateError.codesignFailed(codesign.truncatedCombinedOutput())
        }
        return appURL
    }

    private func copyApp(from source: URL, to destination: URL) throws {
        let result = try ProcessRunner.run(executable: "/usr/bin/ditto", arguments: [source.path, destination.path])
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "AppUpdateService",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: result.truncatedCombinedOutput()]
            )
        }
    }

    private func setSecurePermissions(_ url: URL, mode: mode_t) throws {
        if Darwin.chmod(url.path, mode) != 0 {
            throw AppUpdateError.stagingFailed(
                L10n.f("update_error.chmod_failed", String(mode, radix: 8), String(cString: strerror(errno)))
            )
        }
    }

    private func downloadData(
        from url: URL,
        accept: String?,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else {
            throw AppUpdateError.insecureURL(url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("sing-box-menubar-app/1.0", forHTTPHeaderField: "User-Agent")
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        request.timeoutInterval = 90

        let delegate = DownloadProgressDelegate(onProgress: onProgress ?? { _ in })
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.downloadFailed(L10n.t("update_error.non_http_response"))
        }
        guard (200...299).contains(http.statusCode) else {
            throw AppUpdateError.downloadFailed("HTTP \(http.statusCode)")
        }
        guard let finalURL = http.url, finalURL.scheme?.lowercased() == "https" else {
            throw AppUpdateError.insecureURL(http.url?.absoluteString ?? url.absoluteString)
        }
        return data
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let expected = dataTask.response?.expectedContentLength ?? 0
        guard expected > 0 else { return }
        let received = dataTask.countOfBytesReceived
        let fraction = min(1.0, max(0.0, Double(received) / Double(expected)))
        onProgress(fraction)
    }
}

private struct GitHubAppReleaseDTO: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String
    let publishedAt: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubAppAssetDTO]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubAppAssetDTO: Decodable {
    let name: String
    let browserDownloadURL: String
    let size: Int64
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
        case digest
    }
}
