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
            return "拒绝非 HTTPS 下载地址：\(raw)"
        case .httpError(let code):
            return "下载 sing-box 发布包失败（HTTP \(code)）"
        case .releaseAssetNotFound(let desc):
            return "未在 GitHub Release 中找到匹配资产：\(desc)"
        case .checksumMissing:
            return "发布源缺少 SHA256 校验值，已按安全策略拒绝更新"
        case .checksumMismatch(let expected, let actual):
            return "SHA256 校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已中止更新"
        case .unsafeArchiveEntry(let entry):
            return "压缩包包含不安全路径条目（\(entry)），已拒绝解压"
        case .extractionFailed(let reason):
            return "解压或定位 sing-box 二进制失败：\(reason)"
        }
    }
}

public protocol CoreReleaseFetching: Sendable {
    /// Downloads (or loads in tests) the target release archive, verifies SHA256 strictly,
    /// extracts into `stagingDirectory`, and returns the staged executable binary URL.
    func fetchAndStageRelease(targetVersion: String?, stagingDirectory: URL) async throws -> StagedCoreRelease
}

public final class GitHubCoreReleaseFetcher: CoreReleaseFetching, @unchecked Sendable {
    private let session: URLSession
    private let archSuffix: String

    public init(session: URLSession = .shared, archSuffix: String = "darwin-arm64.tar.gz") {
        self.session = session
        self.archSuffix = archSuffix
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

    public static func extractSHA256(forAssetName assetName: String, fromChecksumText text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline)
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let hash = String(first).lowercased()
            guard isValidSHA256Hex(hash) else { continue }

            // Single-hash .sha256 file (just the hash) or "<hash>  <filename>"
            if parts.count == 1 {
                return hash
            }
            let filePart = String(parts.last!).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let baseName = (filePart as NSString).lastPathComponent
            if baseName == assetName || filePart == assetName {
                return hash
            }
        }
        return nil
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
                throw CoreReleaseFetchError.releaseAssetNotFound("无效版本号 \(trimmed)")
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

        // Resolve expected SHA256 from (1) GitHub API asset digest, (2) dedicated .sha256 asset, or (3) checksums file.
        var expectedSHA256 = Self.extractSHA256(forAssetName: archiveAsset.name, fromDigestField: archiveAsset.digest)

        if expectedSHA256 == nil {
            let checksumCandidates = release.assets.filter { asset in
                let lower = asset.name.lowercased()
                return lower == "\(archiveAsset.name.lowercased()).sha256"
                    || lower == "\(archiveAsset.name.lowercased()).sha256sum"
                    || lower.contains("checksum")
                    || lower.contains("sha256")
            }
            for candidate in checksumCandidates {
                guard let url = URL(string: candidate.browserDownloadURL) else { continue }
                if let textData = try? await downloadHTTPS(url: url, accept: nil),
                   let text = String(data: textData, encoding: .utf8),
                   let parsed = Self.extractSHA256(forAssetName: archiveAsset.name, fromChecksumText: text) {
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

    public static func verifyAndExtractTarGz(archiveURL: URL, into stagingDirectory: URL) throws -> URL {
        // 1. Inspect archive entries first to block ZipSlip / path traversal.
        let listResult = try ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tzf", archiveURL.path],
            workingDirectory: stagingDirectory
        )
        guard listResult.exitCode == 0 else {
            throw CoreReleaseFetchError.extractionFailed("无法校验归档目录：\(listResult.combinedOutput)")
        }

        for rawLine in listResult.stdout.split(whereSeparator: \.isNewline) {
            let entry = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty { continue }
            if entry.hasPrefix("/") || entry.split(separator: "/").contains("..") {
                throw CoreReleaseFetchError.unsafeArchiveEntry(entry)
            }
        }

        // 2. Extract into isolated subdirectory.
        let extractDir = stagingDirectory.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let extractResult = try ProcessRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", archiveURL.path, "-C", extractDir.path],
            workingDirectory: stagingDirectory
        )
        guard extractResult.exitCode == 0 else {
            throw CoreReleaseFetchError.extractionFailed(extractResult.combinedOutput)
        }

        // 3. Locate the `sing-box` binary inside extracted folder.
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: extractDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw CoreReleaseFetchError.extractionFailed("无法遍历解压目录")
        }

        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "sing-box" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                let dest = stagingDirectory.appendingPathComponent("sing-box-staged")
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: fileURL, to: dest)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
                return dest
            }
        }

        throw CoreReleaseFetchError.extractionFailed("压缩包中未找到 sing-box 可执行文件")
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

struct ProcessRunOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        let joined = [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return joined
    }
}

enum ProcessRunner {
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
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ProcessRunOutput(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }
}
