import Foundation

public struct ConfigSyncStatus: Equatable, Sendable {
    public let repoPath: String
    public let branch: String
    public let hasUpstream: Bool
    public let isDirty: Bool
    public let modifiedFileCount: Int
    public let aheadCount: Int
    public let behindCount: Int
    public let lastCommitSummary: String?
    public let checkedAt: Date

    public init(
        repoPath: String,
        branch: String,
        hasUpstream: Bool,
        isDirty: Bool,
        modifiedFileCount: Int,
        aheadCount: Int,
        behindCount: Int,
        lastCommitSummary: String?,
        checkedAt: Date = Date()
    ) {
        self.repoPath = repoPath
        self.branch = branch
        self.hasUpstream = hasUpstream
        self.isDirty = isDirty
        self.modifiedFileCount = modifiedFileCount
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.lastCommitSummary = lastCommitSummary
        self.checkedAt = checkedAt
    }
}

public enum ConfigSyncError: Error, LocalizedError, Equatable, Sendable {
    case emptyPath
    case directoryNotFound(String)
    case notAGitRepository(String)
    case configValidationFailed(String)
    case gitCommandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "尚未绑定本地配置同步仓库目录"
        case .directoryNotFound(let path):
            return "目录不存在：\(path)"
        case .notAGitRepository(let path):
            return "所选目录不是有效的 Git 仓库：\(path)"
        case .configValidationFailed(let detail):
            return "推送前 sing-box check 配置校验失败，已中止推送：\(detail)"
        case .gitCommandFailed(let detail):
            return "Git 操作失败：\(detail)"
        }
    }
}

/// Optional dual-Mac private Git repository sync helper (read-only status, fast-forward pull, validated push).
public struct ConfigSyncService: Sendable {
    public static let gitExecutable = "/usr/bin/git"

    public init() {}

    public func inspectStatus(repoPath: String, fetchRemote: Bool = true) async throws -> ConfigSyncStatus {
        let repoURL = try resolveRepoDirectory(repoPath)

        return try await Task.detached(priority: .userInitiated) {
            let inside = try Self.runGit(["rev-parse", "--is-inside-work-tree"], in: repoURL)
            guard inside.exitCode == 0,
                  inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
                throw ConfigSyncError.notAGitRepository(repoURL.path)
            }

            let branchOut = try Self.runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: repoURL)
            let branch = branchOut.exitCode == 0
                ? branchOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                : "HEAD"

            let statusOut = try Self.runGit(["status", "--porcelain"], in: repoURL)
            let dirtyLines = statusOut.stdout
                .split(whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

            if fetchRemote {
                // Best-effort fetch; offline or missing remote should not block local status inspection.
                _ = try? Self.runGit(["fetch", "--quiet"], in: repoURL)
            }

            let upstreamOut = try Self.runGit(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: repoURL)
            var hasUpstream = false
            var ahead = 0
            var behind = 0
            if upstreamOut.exitCode == 0 {
                hasUpstream = true
                let countOut = try Self.runGit(["rev-list", "--left-right", "--count", "HEAD...@{u}"], in: repoURL)
                if countOut.exitCode == 0 {
                    let parts = countOut.stdout
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(whereSeparator: { $0 == " " || $0 == "\t" })
                    if parts.count == 2 {
                        ahead = Int(parts[0]) ?? 0
                        behind = Int(parts[1]) ?? 0
                    }
                }
            }

            let logOut = try Self.runGit(["log", "-1", "--format=%h %s"], in: repoURL)
            let lastCommit = logOut.exitCode == 0
                ? logOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil

            return ConfigSyncStatus(
                repoPath: repoURL.path,
                branch: branch.isEmpty ? "HEAD" : branch,
                hasUpstream: hasUpstream,
                isDirty: !dirtyLines.isEmpty,
                modifiedFileCount: dirtyLines.count,
                aheadCount: ahead,
                behindCount: behind,
                lastCommitSummary: (lastCommit?.isEmpty == false) ? lastCommit : nil,
                checkedAt: Date()
            )
        }.value
    }

    /// Safely pulls updates using `git pull --ff-only` — NEVER force-resets or discards local edits.
    public func safePull(repoPath: String) async throws -> String {
        let repoURL = try resolveRepoDirectory(repoPath)
        return try await Task.detached(priority: .userInitiated) {
            let inside = try Self.runGit(["rev-parse", "--is-inside-work-tree"], in: repoURL)
            guard inside.exitCode == 0,
                  inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
                throw ConfigSyncError.notAGitRepository(repoURL.path)
            }

            let pullOut = try Self.runGit(["pull", "--ff-only"], in: repoURL)
            guard pullOut.exitCode == 0 else {
                let detail = pullOut.truncatedCombinedOutput(maxBytes: 2048)
                throw ConfigSyncError.gitCommandFailed(detail.isEmpty ? "git pull --ff-only exit \(pullOut.exitCode)" : detail)
            }
            let summary = pullOut.combinedOutput
            return summary.isEmpty ? "已是最新版本（fast-forward）" : summary
        }.value
    }

    /// Validates `config.json` / `config.d` via `sing-box check` (when a sing-box binary is available) before `git push`.
    public func validateAndPush(repoPath: String, singBoxBinaryPath: String? = nil) async throws -> String {
        let repoURL = try resolveRepoDirectory(repoPath)
        return try await Task.detached(priority: .userInitiated) {
            let inside = try Self.runGit(["rev-parse", "--is-inside-work-tree"], in: repoURL)
            guard inside.exitCode == 0,
                  inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
                throw ConfigSyncError.notAGitRepository(repoURL.path)
            }

            if let binary = Self.resolveSingBoxBinary(preferredPath: singBoxBinaryPath),
               let configArg = Self.findConfigArgument(in: repoURL) {
                let checkOut = try ProcessRunner.run(
                    executable: binary,
                    arguments: ["check", "-D", repoURL.path, configArg.flag, configArg.path],
                    workingDirectory: repoURL
                )
                guard checkOut.exitCode == 0 else {
                    let detail = checkOut.truncatedCombinedOutput(maxBytes: 2048)
                    throw ConfigSyncError.configValidationFailed(
                        detail.isEmpty ? "exit code \(checkOut.exitCode)" : detail
                    )
                }
            }

            let pushOut = try Self.runGit(["push"], in: repoURL)
            guard pushOut.exitCode == 0 else {
                let detail = pushOut.truncatedCombinedOutput(maxBytes: 2048)
                throw ConfigSyncError.gitCommandFailed(detail.isEmpty ? "git push exit \(pushOut.exitCode)" : detail)
            }
            let summary = pushOut.combinedOutput
            return summary.isEmpty ? "推送成功" : summary
        }.value
    }

    private func resolveRepoDirectory(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConfigSyncError.emptyPath
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
            throw ConfigSyncError.directoryNotFound(expanded)
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    private static func runGit(_ arguments: [String], in repoURL: URL) throws -> ProcessRunOutput {
        do {
            return try ProcessRunner.run(
                executable: gitExecutable,
                arguments: arguments,
                workingDirectory: repoURL
            )
        } catch {
            throw ConfigSyncError.gitCommandFailed(error.localizedDescription)
        }
    }

    private static func resolveSingBoxBinary(preferredPath: String?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let preferredPath, !preferredPath.isEmpty {
            candidates.append(preferredPath)
        }
        candidates.append("\(HelperConstants.defaultCoreDir)/bin/sing-box")
        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private static func findConfigArgument(in repoURL: URL) -> (flag: String, path: String)? {
        let fm = FileManager.default
        let configJSON = repoURL.appendingPathComponent("config.json")
        if fm.fileExists(atPath: configJSON.path) {
            return ("-c", configJSON.path)
        }
        let configD = repoURL.appendingPathComponent("config.d", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: configD.path, isDirectory: &isDir), isDir.boolValue {
            return ("-C", configD.path)
        }
        return nil
    }
}
