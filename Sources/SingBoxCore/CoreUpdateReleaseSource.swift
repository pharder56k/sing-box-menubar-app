import CryptoKit
import Foundation

public struct StagedCoreRelease: Equatable, Sendable {
    public let versionTag: String
    public let stagedBinaryURL: URL
    public let sha256Hex: String

    public init(versionTag: String, stagedBinaryURL: URL, sha256Hex: String) {
        self.versionTag = versionTag
        self.stagedBinaryURL = stagedBinaryURL
        self.sha256Hex = sha256Hex
    }
}

public enum CoreReleaseFetchError: Error, LocalizedError, Equatable, Sendable {
    case insecureURL(String)
    case httpError(Int)
    case releaseAssetNotFound(String)
    case checksumMissing
    case checksumMismatch(expected: String, actual: String)
    case unsafeArchiveEntry(String)
    case extractionFailed(String)

    public var errorCode: HelperErrorCode {
        switch self {
        case .checksumMissing, .checksumMismatch:
            return .checksumMismatch
        default:
            return .downloadFailed
        }
    }

    public var errorDescription: String? {
        switch self {
        case .insecureURL(let raw):
            return L10n.f("core_fetch_error.insecure_url", raw)
        case .httpError(let code):
            return L10n.f("core_fetch_error.http_error", code)
        case .releaseAssetNotFound(let desc):
            return L10n.f("core_fetch_error.asset_not_found", desc)
        case .checksumMissing:
            return L10n.t("core_fetch_error.checksum_missing")
        case .checksumMismatch(let expected, let actual):
            return L10n.f("update_error.checksum_mismatch", String(expected.prefix(12)), String(actual.prefix(12)))
        case .unsafeArchiveEntry(let entry):
            return L10n.f("core_fetch_error.unsafe_archive_entry", entry)
        case .extractionFailed(let reason):
            return L10n.f("core_fetch_error.extraction_failed", reason)
        }
    }
}

public protocol CoreReleaseFetching: Sendable {
    /// Downloads (or loads in tests) the target release archive, verifies SHA256 strictly,
    /// extracts into `stagingDirectory`, and returns the staged executable binary URL.
    func fetchAndStageRelease(targetVersion: String?, stagingDirectory: URL) async throws -> StagedCoreRelease
}

/// Rejects any HTTP redirect whose destination scheme is not strictly HTTPS.
final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public final class GitHubCoreReleaseFetcher: CoreReleaseFetching, @unchecked Sendable {
    private let session: URLSession
    private let ownsSession: Bool
    private let redirectDelegate: HTTPSOnlyRedirectDelegate?
    private let archSuffix: String

    public init(session: URLSession? = nil, archSuffix: String = "darwin-arm64.tar.gz") {
        self.archSuffix = archSuffix
        if let session {
            self.session = session
            self.ownsSession = false
            self.redirectDelegate = nil
        } else {
            let delegate = HTTPSOnlyRedirectDelegate()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 150
            self.redirectDelegate = delegate
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func extractSHA256(forAssetName assetName: String, fromDigestField digest: String?) -> String? {
        guard let digest = digest?.trimmingCharacters(in: .whitespacesAndNewlines), !digest.isEmpty else {
            return nil
        }
        let cleaned = digest.lowercased().hasPrefix("sha256:")
            ? String(digest.dropFirst("sha256:".count))
            : digest
        return isValidSHA256Hex(cleaned) ? cleaned.lowercased() : nil
    }

    public static func isExactChecksumAsset(_ checksumAssetName: String, forArchive archiveName: String) -> Bool {
        let lowerCandidate = checksumAssetName.lowercased()
        let lowerArchive = archiveName.lowercased()
        return lowerCandidate == "\(lowerArchive).sha256" || lowerCandidate == "\(lowerArchive).sha256sum"
    }

    /// Extracts the SHA256 hex digest for `assetName`.
    /// Single-token hash lines (`parts.count == 1`) are ONLY accepted when `allowSingleTokenHash == true`,
    /// which must only be set when the checksum file name exactly matches `<assetName>.sha256` / `.sha256sum`.
    public static func extractSHA256(
        forAssetName assetName: String,
        fromChecksumText text: String,
        allowSingleTokenHash: Bool = false
    ) -> String? {
        let lines = text.split(whereSeparator: \.isNewline)
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let hash = String(first).lowercased()
            guard isValidSHA256Hex(hash) else { continue }

            if parts.count == 1 {
                if allowSingleTokenHash {
                    return hash
                }
                continue
            }
            let filePart = String(parts.last!).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let baseName = (filePart as NSString).lastPathComponent
            if baseName == assetName || filePart == assetName {
                return hash
            }
        }
        return nil
    }

    /// Prioritizes exact `<archive>.sha256`/`.sha256sum` matches before multi-file checksum manifests,
    /// returning `(assetName, allowSingleTokenHash)` pairs in priority order.
    public static func prioritizedChecksumAssetNames(
        allAssetNames: [String],
        forArchive archiveName: String
    ) -> [(name: String, allowSingleTokenHash: Bool)] {
        var exact: [(String, Bool)] = []
        var manifests: [(String, Bool)] = []

        for name in allAssetNames {
            if isExactChecksumAsset(name, forArchive: archiveName) {
                exact.append((name, true))
                continue
            }
            let lower = name.lowercased()
            // Multi-file manifest names (checksums.txt, SHA256SUMS, etc.) — never single-asset .sha256 of another arch
            if lower.contains("checksum") || lower.contains("sha256sums") || lower == "sha256.txt" {
                manifests.append((name, false))
            } else if lower.contains("sha256") && !lower.hasSuffix(".sha256") && !lower.hasSuffix(".sha256sum") {
                manifests.append((name, false))
            }
        }

        return exact + manifests
    }

    public static func isValidSHA256Hex(_ candidate: String) -> Bool {
        guard candidate.count == 64 else { return false }
        return candidate.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f") || (scalar >= "A" && scalar <= "F")
        }
    }

    public func fetchAndStageRelease(targetVersion: String?, stagingDirectory: URL) async throws -> StagedCoreRelease {
        let metadataURL: URL
        if let targetVersion, !targetVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = targetVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard HelperRequest.isValidVersionTag(trimmed) else {
                throw CoreReleaseFetchError.releaseAssetNotFound(L10n.f("core_fetch_error.invalid_version_tag", trimmed))
            }
            let tag = trimmed.hasPrefix("v") ? trimmed : "v\(trimmed)"
            metadataURL = URL(string: "https://api.github.com/repos/SagerNet/sing-box/releases/tags/\(tag)")!
        } else {
            metadataURL = CoreUpdateChecker.latestReleaseEndpoint
        }

        let metaData = try await downloadHTTPS(url: metadataURL, accept: "application/vnd.github+json")
        let release = try JSONDecoder().decode(GitHubReleaseWithAssetsDTO.self, from: metaData)

        guard let archiveAsset = release.assets.first(where: { $0.name.hasSuffix(archSuffix) }) else {
            throw CoreReleaseFetchError.releaseAssetNotFound(archSuffix)
        }

        // Resolve expected SHA256 from (1) GitHub API asset digest, (2) exact <archive>.sha256/.sha256sum,
        // or (3) multi-file checksums manifest requiring explicit filename match.
        var expectedSHA256 = Self.extractSHA256(forAssetName: archiveAsset.name, fromDigestField: archiveAsset.digest)

        if expectedSHA256 == nil {
            let assetByName = Dictionary(uniqueKeysWithValues: release.assets.map { ($0.name, $0) })
            let prioritized = Self.prioritizedChecksumAssetNames(
                allAssetNames: release.assets.map(\.name),
                forArchive: archiveAsset.name
            )
            for (candidateName, allowSingle) in prioritized {
                guard let candidate = assetByName[candidateName],
                      let url = URL(string: candidate.browserDownloadURL) else { continue }
                if let textData = try? await downloadHTTPS(url: url, accept: nil),
                   let text = String(data: textData, encoding: .utf8),
                   let parsed = Self.extractSHA256(
                       forAssetName: archiveAsset.name,
                       fromChecksumText: text,
                       allowSingleTokenHash: allowSingle
                   ) {
                    expectedSHA256 = parsed
                    break
                }
            }
        }

        guard let expectedHash = expectedSHA256 else {
            throw CoreReleaseFetchError.checksumMissing
        }

        guard let archiveURL = URL(string: archiveAsset.browserDownloadURL) else {
            throw CoreReleaseFetchError.insecureURL(archiveAsset.browserDownloadURL)
        }
        let archiveData = try await downloadHTTPS(url: archiveURL, accept: "application/octet-stream")
        let actualHash = Self.sha256Hex(of: archiveData)

        guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
            throw CoreReleaseFetchError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        let archiveFile = stagingDirectory.appendingPathComponent("release.tar.gz")
        try archiveData.write(to: archiveFile, options: [.atomic])

        let stagedBinary = try Self.verifyAndExtractTarGz(archiveURL: archiveFile, into: stagingDirectory)
        return StagedCoreRelease(
            versionTag: release.tagName,
            stagedBinaryURL: stagedBinary,
            sha256Hex: actualHash
        )
    }

    /// Validates `tar -tvzf` verbose entries: only regular files (`-`) and directories (`d`) are allowed;
    /// symlinks (`l`), hardlinks (`h`), device nodes (`b`/`c`), FIFOs (`p`), etc. are strictly rejected.
    public static func validateTarVerboseListing(_ output: String) throws {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let firstChar = line.first else { continue }
            guard firstChar == "-" || firstChar == "d" else {
                throw CoreReleaseFetchError.unsafeArchiveEntry(L10n.f("core_fetch_error.disallowed_entry_type", String(firstChar), line))
            }
            if line.contains(" -> ") || line.contains(" link to ") {
                throw CoreReleaseFetchError.unsafeArchiveEntry(L10n.f("core_fetch_error.disallowed_link_entry", line))
            }
        }
    }

    public static func verifyAndExtractTarGz(archiveURL: URL, into stagingDirectory: URL) throws -> URL {
        // 1a. Verbose inspection via `tar -tvzf` to reject symlinks, hardlinks, device nodes, and FIFOs.
        let verboseResult = try ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tvzf", archiveURL.path],
            workingDirectory: stagingDirectory
        )
        guard verboseResult.exitCode == 0 else {
            throw CoreReleaseFetchError.extractionFailed(L10n.f("core_fetch_error.verify_archive_types_failed", verboseResult.truncatedCombinedOutput()))
        }
        try validateTarVerboseListing(verboseResult.combinedOutput)

        // 1b. Path listing via `tar -tzf` to block ZipSlip / absolute paths / `..` traversal.
        let listResult = try ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tzf", archiveURL.path],
            workingDirectory: stagingDirectory
        )
        guard listResult.exitCode == 0 else {
            throw CoreReleaseFetchError.extractionFailed(L10n.f("core_fetch_error.verify_archive_paths_failed", listResult.truncatedCombinedOutput()))
        }

        for rawLine in listResult.stdout.split(whereSeparator: \.isNewline) {
            let entry = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty { continue }
            if entry.hasPrefix("/") || entry.contains("\0") || entry.split(separator: "/").contains("..") {
                throw CoreReleaseFetchError.unsafeArchiveEntry(entry)
            }
        }

        // 2. Extract into isolated 0700 subdirectory stripping ownership, permissions, xattrs, ACLs, and flags.
        let extractDir = stagingDirectory.appendingPathComponent("extracted", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: extractDir.path)

        let extractResult = try ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: [
                "--no-same-owner",
                "--no-same-permissions",
                "--no-xattrs",
                "--no-acls",
                "--no-fflags",
                "-xzf",
                archiveURL.path,
                "-C",
                extractDir.path
            ],
            workingDirectory: stagingDirectory
        )
        guard extractResult.exitCode == 0 else {
            throw CoreReleaseFetchError.extractionFailed(extractResult.truncatedCombinedOutput())
        }

        // 3. Locate the `sing-box` regular file inside `extractDir`, verifying no symlinks & canonical containment.
        let canonicalExtractDir = extractDir.resolvingSymlinksInPath().standardizedFileURL
        let extractPrefix = canonicalExtractDir.path.hasSuffix("/")
            ? canonicalExtractDir.path
            : canonicalExtractDir.path + "/"

        guard let enumerator = fm.enumerator(
            at: extractDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw CoreReleaseFetchError.extractionFailed(L10n.t("core_fetch_error.enumerate_dir_failed"))
        }

        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "sing-box" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else {
                throw CoreReleaseFetchError.unsafeArchiveEntry(L10n.t("core_fetch_error.binary_not_regular"))
            }
            let canonicalFile = fileURL.resolvingSymlinksInPath().standardizedFileURL
            guard canonicalFile.path.hasPrefix(extractPrefix) else {
                throw CoreReleaseFetchError.unsafeArchiveEntry(L10n.f("core_fetch_error.path_escape", canonicalFile.path))
            }

            let dest = stagingDirectory.appendingPathComponent("sing-box-staged")
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: canonicalFile, to: dest)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
            return dest
        }

        throw CoreReleaseFetchError.extractionFailed(L10n.t("core_fetch_error.binary_missing"))
    }

    private func downloadHTTPS(url: URL, accept: String?) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else {
            throw CoreReleaseFetchError.insecureURL(url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("sing-box-menubar-helper/\(HelperConstants.helperVersion)", forHTTPHeaderField: "User-Agent")
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        request.timeoutInterval = 90

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CoreReleaseFetchError.httpError(-1)
        }
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location"),
           !location.lowercased().hasPrefix("https://") {
            throw CoreReleaseFetchError.insecureURL(location)
        }
        if let finalURL = http.url, finalURL.scheme?.lowercased() != "https" {
            throw CoreReleaseFetchError.insecureURL(finalURL.absoluteString)
        }
        guard (200...299).contains(http.statusCode) else {
            throw CoreReleaseFetchError.httpError(http.statusCode)
        }
        return data
    }
}

private struct GitHubReleaseWithAssetsDTO: Decodable {
    let tagName: String
    let assets: [GitHubAssetDTO]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}

private struct GitHubAssetDTO: Decodable {
    let name: String
    let browserDownloadURL: String
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}

public struct ProcessRunOutput: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Truncates combined output to `maxBytes` UTF-8 bytes so oversized subprocess logs never exceed the 64KB wire cap.
    public func truncatedCombinedOutput(maxBytes: Int = 6_144) -> String {
        let full = combinedOutput
        let utf8 = full.utf8
        guard utf8.count > maxBytes else { return full }
        var endIndex = full.startIndex
        var count = 0
        for idx in full.indices {
            let charLen = String(full[idx]).utf8.count
            if count + charLen > maxBytes { break }
            count += charLen
            endIndex = full.index(after: idx)
        }
        return String(full[..<endIndex]) + "…[truncated]"
    }
}

/// Thread-safe data accumulator for concurrent pipe draining.
private final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

enum ProcessRunner {
    /// Runs a child process while draining stdout and stderr concurrently to avoid 64KB pipe deadlocks.
    static func run(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil
    ) throws -> ProcessRunOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let stdoutBuf = PipeBuffer()
        let stderrBuf = PipeBuffer()
        let group = DispatchGroup()
        let ioQueue = DispatchQueue.global(qos: .userInitiated)

        group.enter()
        ioQueue.async {
            stdoutBuf.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.enter()
        ioQueue.async {
            stderrBuf.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        return ProcessRunOutput(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutBuf.get(), encoding: .utf8) ?? "",
            stderr: String(data: stderrBuf.get(), encoding: .utf8) ?? ""
        )
    }
}
