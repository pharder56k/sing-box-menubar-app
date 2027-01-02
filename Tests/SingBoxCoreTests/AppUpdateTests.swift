import Foundation
import Testing
@testable import SingBoxCore

@Suite("AppUpdateService Pure Logic")
struct AppUpdateTests {

    // MARK: - SemVer comparison boundaries

    @Test("SemVer: strict 3-component comparison with v prefix")
    func semverStrictComparison() throws {
        #expect(try AppUpdateService.isNewer(latestVersion: "v1.2.4", than: "1.2.3"))
        #expect(try AppUpdateService.isNewer(latestVersion: "1.3.0", than: "v1.2.9"))
        #expect(try AppUpdateService.isNewer(latestVersion: "2.0.0", than: "1.99.99"))
        #expect(!(try AppUpdateService.isNewer(latestVersion: "1.2.3", than: "1.2.3")))
        #expect(!(try AppUpdateService.isNewer(latestVersion: "v1.2.3", than: "1.2.3")))
        #expect(!(try AppUpdateService.isNewer(latestVersion: "1.2.2", than: "1.2.3")))
        // Prerelease sorts below stable, as in SemanticVersion ordering.
        #expect(!(try AppUpdateService.isNewer(latestVersion: "1.3.0-beta.1", than: "1.3.0")))
        #expect(try AppUpdateService.isNewer(latestVersion: "1.3.0", than: "1.3.0-beta.1"))
    }

    @Test("SemVer: invalid versions are rejected with invalidVersion")
    func semverInvalidRejected() {
        for raw in ["1.2", "1.2.3.4", "a.b.c", "", "v", "1..3", "-1.2.3", "latest"] {
            #expect(throws: AppUpdateError.self) {
                _ = try AppUpdateService.parseVersion(raw)
            }
        }
        // Negative component is rejected because Int("-1") splits on '-' as prerelease.
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.isNewer(latestVersion: "bogus-tag", than: "1.0.0")
        }
    }

    // MARK: - GitHub release JSON parsing

    private func releaseJSON(draft: Bool = false, prerelease: Bool = false, tag: String = "v0.5.0") -> Data {
        let json = """
        {
          "tag_name": "\(tag)",
          "name": "SingBoxMenuBar \(tag)",
          "body": "- 新功能 A\\n- 修复 B",
          "html_url": "https://github.com/pharder56k/sing-box-menubar-app/releases/tag/\(tag)",
          "published_at": "2026-07-01T12:00:00Z",
          "draft": \(draft),
          "prerelease": \(prerelease),
          "assets": [
            { "name": "SingBoxMenuBar-0.5.0.dmg", "browser_download_url": "https://github.com/pharder56k/sing-box-menubar-app/releases/download/\(tag)/SingBoxMenuBar-0.5.0.dmg", "size": 1234567, "digest": "sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" },
            { "name": "SingBoxMenuBar-0.5.0.dmg.sha256", "browser_download_url": "https://github.com/pharder56k/sing-box-menubar-app/releases/download/\(tag)/SingBoxMenuBar-0.5.0.dmg.sha256", "size": 90 }
          ]
        }
        """
        return Data(json.utf8)
    }

    @Test("Release JSON: parses stable release, selects dmg + sha256 assets, normalizes digest")
    func releaseJSONParsing() throws {
        let payload = try AppUpdateService.decodeReleasePayload(from: releaseJSON())
        #expect(payload.tagName == "v0.5.0")
        #expect(payload.dmgAssetName == "SingBoxMenuBar-0.5.0.dmg")
        #expect(payload.dmgSizeBytes == 1234567)
        #expect(payload.dmgDigestSHA256 == String(repeating: "a", count: 64))
        #expect(payload.sha256AssetURL?.absoluteString.hasSuffix(".dmg.sha256") == true)
        #expect(payload.publishedAt != nil)

        let info = try AppUpdateService.makeAppUpdateInfo(from: payload)
        #expect(info.version == "0.5.0")
        #expect(info.tagName == "v0.5.0")
        #expect(info.title == "SingBoxMenuBar v0.5.0")
    }

    @Test("Release JSON: draft and prerelease are ignored")
    func releaseJSONDraftPrereleaseIgnored() {
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.decodeReleasePayload(from: releaseJSON(draft: true))
        }
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.decodeReleasePayload(from: releaseJSON(prerelease: true))
        }
    }

    @Test("Release JSON: invalid tag_name and missing dmg asset are rejected")
    func releaseJSONInvalidTagAndMissingAsset() {
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.decodeReleasePayload(from: releaseJSON(tag: "not-a-version"))
        }
        let noDMG = Data("""
        {"tag_name":"v0.5.0","name":"x","body":"","html_url":"https://example.com","published_at":null,"draft":false,"prerelease":false,"assets":[]}
        """.utf8)
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.decodeReleasePayload(from: noDMG)
        }
    }

    // MARK: - SHA256 text parsing & computation

    @Test("SHA256 text: '<hex>  filename' and bare hex both parse; wrong filename rejected")
    func sha256TextParsing() throws {
        let hex = String(repeating: "ab", count: 32) // 64 hex chars
        #expect(try AppUpdateService.extractSHA256(
            fromChecksumText: "\(hex)  SingBoxMenuBar-0.5.0.dmg\n",
            dmgAssetName: "SingBoxMenuBar-0.5.0.dmg"
        ) == hex)
        #expect(try AppUpdateService.extractSHA256(
            fromChecksumText: "\(hex)\n",
            dmgAssetName: "SingBoxMenuBar-0.5.0.dmg"
        ) == hex)
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.extractSHA256(
                fromChecksumText: "\(hex)  Other.dmg\n",
                dmgAssetName: "SingBoxMenuBar-0.5.0.dmg"
            )
        }
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateService.extractSHA256(
                fromChecksumText: "not-a-hash  SingBoxMenuBar-0.5.0.dmg\n",
                dmgAssetName: "SingBoxMenuBar-0.5.0.dmg"
            )
        }
    }

    @Test("SHA256 computation matches known vector and detects mismatch")
    func sha256Computation() {
        // SHA256("") known vector.
        #expect(AppUpdateService.sha256Hex(of: Data())
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let data = Data("hello".utf8)
        let hex = AppUpdateService.sha256Hex(of: data)
        #expect(hex.count == 64)
        #expect(hex != AppUpdateService.sha256Hex(of: Data("hellp".utf8)))
        #expect(hex.caseInsensitiveCompare(hex.uppercased()) == .orderedSame)
    }

    // MARK: - Helper staged-app validation (pure / temp-dir DI)

    private func writeMenuBarApp(at appURL: URL, bundleID: String, shortVersion: String) throws {
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": "1"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
    }

    private func makeAppBundle(
        in tempRoot: URL,
        bundleID: String,
        shortVersion: String,
        buildVersion: String = "10",
        name: String = "SingBoxMenuBar.app"
    ) throws -> URL {
        let appURL = tempRoot.appendingPathComponent("Staged/\(name)", isDirectory: true)
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        return appURL
    }

    @Test("Helper validation: accepts new bundle id/version, rejects id mismatch, wrong version, not-newer")
    func helperStagedBundleValidation() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sb-appupdate-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let good = try makeAppBundle(
            in: tempRoot,
            bundleID: "com.harder.sing-box-menubar",
            shortVersion: "0.5.0"
        )
        let current = try makeAppBundle(
            in: tempRoot,
            bundleID: "com.harder.sing-box-menubar",
            shortVersion: "0.4.0",
            name: "Current.app"
        )

        // Happy path: newer than installed current.
        let info = try HelperDaemonEngine.validateStagedAppBundle(
            stagedAppURL: good, expectedVersion: "0.5.0", currentAppURL: current
        )
        #expect(info.shortVersion == "0.5.0")
        #expect(info.identifier == "com.harder.sing-box-menubar")

        // Bundle ID mismatch.
        let wrongID = try makeAppBundle(
            in: tempRoot, bundleID: "com.evil.app", shortVersion: "0.5.0", name: "WrongID.app"
        )
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: wrongID, expectedVersion: "0.5.0", currentAppURL: current
            )
        }

        // Expected-version mismatch (payload not what staging claimed).
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: good, expectedVersion: "9.9.9", currentAppURL: current
            )
        }

        // Not strictly newer than installed (downgrade / same version installs rejected).
        let same = try makeAppBundle(
            in: tempRoot, bundleID: "com.harder.sing-box-menubar", shortVersion: "0.4.0", name: "Same.app"
        )
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: same, expectedVersion: "0.4.0", currentAppURL: current
            )
        }
        let older = try makeAppBundle(
            in: tempRoot, bundleID: "com.harder.sing-box-menubar", shortVersion: "0.3.0", name: "Older.app"
        )
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: older, expectedVersion: "0.3.0", currentAppURL: current
            )
        }
    }

    @Test("Helper validation: path escape outside Updates/Staged is rejected")
    func helperStagedPathEscapeRejected() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("sb-appupdate-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        // Legit staged app inside ~/Library/Application Support/SingBoxMenuBar/Updates/Staged/
        let legit = try makeAppBundle(
            in: home.appendingPathComponent("Library/Application Support/SingBoxMenuBar/Updates", isDirectory: true),
            bundleID: "com.harder.sing-box-menubar",
            shortVersion: "0.5.0"
        )
        let resolved = try HelperDaemonEngine.validateStagedAppLocation(
            stagedAppPath: legit.path, homeDirectory: home.path
        )
        #expect(resolved.lastPathComponent == "SingBoxMenuBar.app")

        // Outside the Staged root entirely.
        let outside = home.appendingPathComponent("Downloads/SingBoxMenuBar.app", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppLocation(
                stagedAppPath: outside.path, homeDirectory: home.path
            )
        }

        // '..' traversal segment.
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppLocation(
                stagedAppPath: legit.path + "/../../Downloads/SingBoxMenuBar.app",
                homeDirectory: home.path
            )
        }

        // Wrong bundle name inside Staged root.
        let wrongName = legit.deletingLastPathComponent().appendingPathComponent("Other.app", isDirectory: true)
        try FileManager.default.createDirectory(at: wrongName, withIntermediateDirectories: true)
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppLocation(
                stagedAppPath: wrongName.path, homeDirectory: home.path
            )
        }

        // Nonexistent path.
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedAppLocation(
                stagedAppPath: home.path + "/Library/Application Support/SingBoxMenuBar/Updates/Staged/Nope.app",
                homeDirectory: home.path
            )
        }
    }

    @Test("Official digest verifier accepts matching DMG and rejects tampering; path validator requires a regular DMG")
    func officialDMGChecks() throws {
        let bytes = Data("trusted release image".utf8)
        let digest = SyncCrypto.sha256Hex(bytes)
        #expect(HelperDaemonEngine.verifyOfficialDMGDigest(data: bytes, officialDigest: digest))
        #expect(!HelperDaemonEngine.verifyOfficialDMGDigest(data: Data("modified".utf8), officialDigest: digest))
        #expect(!HelperDaemonEngine.verifyOfficialDMGDigest(data: bytes, officialDigest: String(repeating: "0", count: 64)))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sb-dmg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let updates = home.appendingPathComponent("Library/Application Support/SingBoxMenuBar/Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        let dmg = updates.appendingPathComponent("release.dmg")
        try bytes.write(to: dmg)
        #expect(try HelperDaemonEngine.validateStagedDMGLocation(path: dmg.path, homeDirectory: home.path) == dmg)
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedDMGLocation(path: updates.appendingPathComponent("nested/release.dmg").path, homeDirectory: home.path)
        }
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedDMGLocation(path: updates.appendingPathComponent("missing.dmg").path, homeDirectory: home.path)
        }
        let symlink = updates.appendingPathComponent("link.dmg")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: dmg)
        #expect(throws: StagedAppPathError.self) {
            _ = try HelperDaemonEngine.validateStagedDMGLocation(path: symlink.path, homeDirectory: home.path)
        }
    }

    @Test("Interrupted app swap restores an old bundle when current path is missing")
    func interruptedSwapRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-swap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let backups = root.appendingPathComponent("app-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let old = try makeAppBundle(in: apps, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8", name: ".SingBoxMenuBar.app.old.test")
        let current = apps.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let state = ["currentAppPath": current.path, "oldAppPath": old.path, "backupAppPath": backups.appendingPathComponent("SingBoxMenuBar-previous.app").path]
        try JSONSerialization.data(withJSONObject: state).write(to: backups.appendingPathComponent("app-swap-state.json"))
        HelperDaemonEngine.recoverInterruptedAppSwapIfNeeded(applicationsDir: apps, backupDir: backups)
        #expect(FileManager.default.fileExists(atPath: current.appendingPathComponent("Contents/Info.plist").path))
        #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("app-swap-state.json").path))
    }

    @Test("prepared swap state before the first rename leaves the live app untouched")
    func preparedSwapCrashClearsStateWithoutMovingApps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-swap-prepared-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let backups = root.appendingPathComponent("app-backups", isDirectory: true)
        let current = apps.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let staged = root.appendingPathComponent("staging/SingBoxMenuBar.app", isDirectory: true)
        let old = apps.appendingPathComponent(".SingBoxMenuBar.app.old.prepared", isDirectory: true)
        let backup = backups.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        try writeMenuBarApp(at: current, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        try writeMenuBarApp(at: staged, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.9")
        try writeMenuBarApp(at: backup, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        let state: [String: String] = [
            "phase": "prepared",
            "currentAppPath": current.path,
            "oldAppPath": old.path,
            "newAppPath": staged.path,
            "backupAppPath": backup.path
        ]
        try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: backups.appendingPathComponent("app-swap-state.json"))
        HelperDaemonEngine.recoverInterruptedAppSwapIfNeeded(applicationsDir: apps, backupDir: backups)
        #expect(AppUpdateService.readBundleInfo(atAppURL: current)?.shortVersion == "0.6.8")
        #expect(AppUpdateService.readBundleInfo(atAppURL: staged)?.shortVersion == "0.6.9")
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("app-swap-state.json").path))
    }

    @Test("newMoved validation failure rolls the previous bundle back and clears state")
    func newMovedValidationFailureRollsBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-swap-newmoved-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let backups = root.appendingPathComponent("app-backups", isDirectory: true)
        let current = apps.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let staged = root.appendingPathComponent("staging/SingBoxMenuBar.app", isDirectory: true)
        let backup = backups.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        try writeMenuBarApp(at: current, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        try writeMenuBarApp(at: staged, bundleID: "com.evil.swap", shortVersion: "0.6.9")
        try writeMenuBarApp(at: backup, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        #expect(throws: StagedAppPathError.self) {
            try HelperDaemonEngine.swapInstalledApp(
                newAppURL: staged,
                currentAppURL: current,
                backupAppURL: backup,
                stateDirectory: backups
            )
        }
        #expect(AppUpdateService.readBundleInfo(atAppURL: current)?.identifier == AppUpdateService.bundleIdentifier)
        #expect(AppUpdateService.readBundleInfo(atAppURL: current)?.shortVersion == "0.6.8")
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("app-swap-state.json").path))
        let leftovers = try FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
        #expect(!leftovers.contains { $0.lastPathComponent.hasPrefix(".SingBoxMenuBar.app.old.") })
    }

    @Test("newMoved crash recovery restores the previous bundle even when the new bundle looks valid")
    func newMovedCrashRecoveryRestoresPreviousBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-swap-newmoved-recover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let backups = root.appendingPathComponent("app-backups", isDirectory: true)
        let current = apps.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let old = apps.appendingPathComponent(".SingBoxMenuBar.app.old.crash", isDirectory: true)
        let backup = backups.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        try writeMenuBarApp(at: current, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.9")
        try writeMenuBarApp(at: old, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        try writeMenuBarApp(at: backup, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        let state: [String: String] = [
            "phase": "newMoved",
            "currentAppPath": current.path,
            "oldAppPath": old.path,
            "newAppPath": current.path,
            "backupAppPath": backup.path
        ]
        try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: backups.appendingPathComponent("app-swap-state.json"))
        HelperDaemonEngine.recoverInterruptedAppSwapIfNeeded(applicationsDir: apps, backupDir: backups)
        #expect(AppUpdateService.readBundleInfo(atAppURL: current)?.shortVersion == "0.6.8")
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("app-swap-state.json").path))
    }

    @Test("newMoved rollback failure keeps the state file, old bundle, and backup")
    func newMovedRollbackFailureKeepsRecoveryState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-swap-rollback-fail-\(UUID().uuidString)", isDirectory: true)
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let backups = root.appendingPathComponent("app-backups", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path)
            try? FileManager.default.removeItem(at: root)
        }
        let current = apps.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let old = apps.appendingPathComponent(".SingBoxMenuBar.app.old.crash", isDirectory: true)
        let backup = backups.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        try writeMenuBarApp(at: current, bundleID: "com.evil.swap", shortVersion: "9.9.9")
        try writeMenuBarApp(at: old, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        try writeMenuBarApp(at: backup, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.8")
        let state: [String: String] = [
            "phase": "newMoved",
            "currentAppPath": current.path,
            "oldAppPath": old.path,
            "newAppPath": current.path,
            "backupAppPath": backup.path
        ]
        let stateURL = backups.appendingPathComponent("app-swap-state.json")
        try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: stateURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: apps.path)
        HelperDaemonEngine.recoverInterruptedAppSwapIfNeeded(applicationsDir: apps, backupDir: backups)
        #expect(FileManager.default.fileExists(atPath: stateURL.path))
        #expect(AppUpdateService.readBundleInfo(atAppURL: old)?.shortVersion == "0.6.8")
        #expect(AppUpdateService.readBundleInfo(atAppURL: backup)?.shortVersion == "0.6.8")
        #expect(AppUpdateService.readBundleInfo(atAppURL: current)?.identifier == "com.evil.swap")
    }

    // MARK: - Repeated / second self-update regression (0.4.1 -> 0.4.2 -> 0.4.3)

    /// Regression: Foundation's `Bundle(path:)` caches `Info.plist` by path for the life of
    /// the process. A long-lived helper that validated 0.4.1 at `Staged/SingBoxMenuBar.app`
    /// and later validated 0.4.2 at the same path reported "期望 0.4.2，实际 0.4.1".
    /// Rewriting the plist at a fixed path must be observed fresh by both the App-side
    /// reader and the helper-side validator, and the location validator must accept the
    /// per-attempt session layout while still rejecting escapes.
    @Test("Second update: same-path rewrite 0.4.1 -> 0.4.2 -> 0.4.3 is read fresh (no Bundle cache), session path accepted")
    func repeatedStagedUpdateReadsFreshVersion() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("sb-appupdate-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let updatesDir = home.appendingPathComponent(
            "Library/Application Support/SingBoxMenuBar/Updates", isDirectory: true)
        let stagedDir = updatesDir.appendingPathComponent("Staged", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)

        func writeShortVersion(_ version: String, at appURL: URL) throws {
            let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": "com.harder.sing-box-menubar",
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        }

        // --- Fixed legacy path: overwrite in place three times (the exact bug shape) ---
        let fixedApp = stagedDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        try writeShortVersion("0.4.1", at: fixedApp)
        #expect(AppUpdateService.readBundleInfo(atAppURL: fixedApp)?.shortVersion == "0.4.1")
        #expect(try HelperDaemonEngine.bundleInfo(atAppURL: fixedApp).shortVersion == "0.4.1")

        try writeShortVersion("0.4.2", at: fixedApp)
        #expect(AppUpdateService.readBundleInfo(atAppURL: fixedApp)?.shortVersion == "0.4.2")
        let info042 = try HelperDaemonEngine.bundleInfo(atAppURL: fixedApp)
        #expect(info042.shortVersion == "0.4.2")
        // Helper must not reject with the stale-cached "实际 0.4.1".
        _ = try HelperDaemonEngine.validateStagedAppBundle(
            stagedAppURL: fixedApp, expectedVersion: "0.4.2", currentAppURL: nil)

        try writeShortVersion("0.4.3", at: fixedApp)
        #expect(AppUpdateService.readBundleInfo(atAppURL: fixedApp)?.shortVersion == "0.4.3")
        #expect(try HelperDaemonEngine.bundleInfo(atAppURL: fixedApp).shortVersion == "0.4.3")
        _ = try HelperDaemonEngine.validateStagedAppBundle(
            stagedAppURL: fixedApp, expectedVersion: "0.4.3", currentAppURL: nil)

        // --- New per-attempt session layout: Staged/<version>-<uuid>/SingBoxMenuBar.app ---
        // The 0.4.0/0.4.1 helper's validateStagedAppLocation only requires the app to be
        // under Updates/Staged/ and named SingBoxMenuBar.app (verified against git tags
        // v0.4.0..v0.4.2, where the function is unchanged), so session paths must pass,
        // including a nested-looking session dir name.
        for attemptVersion in ["0.4.2", "0.4.3"] {
            let sessionApp = AppUpdateService.stagedAppURL(
                stagingDirectory: stagedDir, version: attemptVersion)
            #expect(sessionApp.lastPathComponent == "SingBoxMenuBar.app")
            #expect(sessionApp.deletingLastPathComponent().deletingLastPathComponent() == stagedDir)
            try writeShortVersion(attemptVersion, at: sessionApp)
            let resolved = try HelperDaemonEngine.validateStagedAppLocation(
                stagedAppPath: sessionApp.path, homeDirectory: home.path)
            #expect(resolved.lastPathComponent == "SingBoxMenuBar.app")
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: resolved, expectedVersion: attemptVersion, currentAppURL: nil)
            // Staging must never nest SingBoxMenuBar.app/SingBoxMenuBar.app.
            #expect(!FileManager.default.fileExists(
                atPath: sessionApp.appendingPathComponent("SingBoxMenuBar.app").path))
        }

        // Session-removal helper removes only the session dir, leaving siblings intact.
        let sessionApp = AppUpdateService.stagedAppURL(stagingDirectory: stagedDir, version: "0.4.2")
        try writeShortVersion("0.4.2", at: sessionApp)
        AppUpdateService.removeStagedSession(at: sessionApp)
        #expect(!FileManager.default.fileExists(atPath: sessionApp.path))
        #expect(FileManager.default.fileExists(atPath: fixedApp.path))
    }

    @Test("Stale cleanup: temp DMGs and not-newer staged apps removed; newer staged app kept")
    func cleanupStaleUpdatesKeepsNewerStagedApp() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sb-appupdate-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let updatesDir = root.appendingPathComponent("Updates", isDirectory: true)
        let stagedDir = updatesDir.appendingPathComponent("Staged", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)

        func writeShortVersion(_ version: String, at appURL: URL) throws {
            let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": "com.harder.sing-box-menubar",
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        }

        // Leftover from a completed 0.4.0 -> 0.4.1 install + a temp DMG download.
        let legacyStaged = stagedDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        try writeShortVersion("0.4.1", at: legacyStaged)
        let tempDMG = updatesDir.appendingPathComponent("SingBoxMenuBar-v0.4.2-\(UUID().uuidString).dmg")
        try Data("not-a-real-dmg".utf8).write(to: tempDMG)

        // A newer staged app (manual-install fallback payload) must survive cleanup.
        let newerSession = AppUpdateService.stagedAppURL(stagingDirectory: stagedDir, version: "0.4.3")
        try writeShortVersion("0.4.3", at: newerSession)

        AppUpdateService.cleanupStaleUpdates(
            updatesDirectory: updatesDir, currentVersion: "0.4.1")

        #expect(!FileManager.default.fileExists(atPath: legacyStaged.path))
        #expect(!FileManager.default.fileExists(atPath: tempDMG.path))
        #expect(FileManager.default.fileExists(atPath: newerSession.path))
    }

    @Test("dittoCopyRootOwned refuses same-path or symlink-aliased self-copy without deleting source")
    func dittoCopyRootOwnedSamePathGuard() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sb-ditto-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let appURL = root.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        try writeMenuBarApp(at: appURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.11")
        let marker = appURL.appendingPathComponent("Contents/marker.txt")
        try Data("keep-me".utf8).write(to: marker)

        // 1. Exact same path must throw and never remove source.
        #expect(throws: Error.self) {
            try HelperDaemonEngine.dittoCopyRootOwned(from: appURL, to: appURL)
        }
        #expect(fm.fileExists(atPath: marker.path))

        // 2. Unstandardized equivalent path must throw and never remove source.
        let unstandardizedDest = root
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("..", isDirectory: true)
            .appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        #expect(throws: Error.self) {
            try HelperDaemonEngine.dittoCopyRootOwned(from: appURL, to: unstandardizedDest)
        }
        #expect(fm.fileExists(atPath: marker.path))

        // 3. Symlink alias resolving to the same directory must throw and never remove source.
        let aliasURL = root.appendingPathComponent("alias.app", isDirectory: true)
        try fm.createSymbolicLink(at: aliasURL, withDestinationURL: appURL)
        #expect(throws: Error.self) {
            try HelperDaemonEngine.dittoCopyRootOwned(from: appURL, to: aliasURL)
        }
        #expect(fm.fileExists(atPath: marker.path))
    }

    @Test("Isolated root staging copies into target staging, swaps atomically, preserves helper source, and cleans up")
    func isolatedRootStagingCopyAndAtomicSwapEndToEnd() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sb-stage-swap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let applicationsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let backupDir = root.appendingPathComponent("app-backups", isDirectory: true)
        let mountedDir = root.appendingPathComponent("mounted-dmg", isDirectory: true)
        let rootStagingDir = root.appendingPathComponent("app-staging/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: applicationsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: mountedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rootStagingDir, withIntermediateDirectories: true)

        let currentAppURL = applicationsDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let backupAppURL = backupDir.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        let mountedAppURL = mountedDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)

        try writeMenuBarApp(at: currentAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.10")
        try writeMenuBarApp(at: backupAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.10")
        try writeMenuBarApp(at: mountedAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.11")
        let mountedHelper = mountedAppURL.appendingPathComponent("Contents/MacOS/SingBoxHelper")
        try fm.createDirectory(at: mountedHelper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: mountedHelper)
        _ = Darwin.chmod(mountedHelper.path, 0o755)

        let stagedAppURL = HelperDaemonEngine.rootStagedAppURL(in: rootStagingDir)
        let stagingAppURL = HelperDaemonEngine.targetStagingAppURL(for: currentAppURL)

        // Root staging and /Applications staging must never share a path.
        #expect(stagedAppURL.standardizedFileURL != stagingAppURL.standardizedFileURL)
        #expect(stagedAppURL.deletingLastPathComponent().standardizedFileURL == rootStagingDir.standardizedFileURL)
        #expect(stagingAppURL.deletingLastPathComponent().standardizedFileURL == applicationsDir.standardizedFileURL)
        #expect(stagingAppURL.lastPathComponent == ".SingBoxMenuBar.app.staging")

        do {
            defer { try? fm.removeItem(at: rootStagingDir) }

            // Step 4: extract mounted DMG app into isolated rootStagingDir without touching Applications.
            try HelperDaemonEngine.dittoCopyRootOwned(from: mountedAppURL, to: stagedAppURL)
            #expect(!fm.fileExists(atPath: stagingAppURL.path))
            _ = try HelperDaemonEngine.validateStagedAppBundle(
                stagedAppURL: stagedAppURL,
                expectedVersion: "0.6.11",
                currentAppURL: currentAppURL
            )

            // Seed a stale leftover at target staging to prove step 7 replaces it without harming stagedAppURL.
            try writeMenuBarApp(at: stagingAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.9")

            // Step 7: copy from isolated root staging into Applications/.SingBoxMenuBar.app.staging.
            try HelperDaemonEngine.dittoCopyRootOwned(from: stagedAppURL, to: stagingAppURL)

            // Step 8: atomic swap into currentAppURL.
            try HelperDaemonEngine.swapInstalledApp(
                newAppURL: stagingAppURL,
                currentAppURL: currentAppURL,
                backupAppURL: backupAppURL,
                stateDirectory: backupDir
            )

            // Live app is updated; root-staged helper binary remains intact for step 9.
            #expect(AppUpdateService.readBundleInfo(atAppURL: currentAppURL)?.shortVersion == "0.6.11")
            let stagedHelper = stagedAppURL.appendingPathComponent("Contents/MacOS/SingBoxHelper")
            #expect(fm.isExecutableFile(atPath: stagedHelper.path))

            // Target directory and state file have no staging/old leftovers.
            #expect(!fm.fileExists(atPath: stagingAppURL.path))
            let appDirItems = try fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)
            #expect(appDirItems.map(\.lastPathComponent) == ["SingBoxMenuBar.app"])
            #expect(!fm.fileExists(atPath: backupDir.appendingPathComponent("app-swap-state.json").path))
        }

        // Outer defer removed the isolated root staging directory cleanly.
        #expect(!fm.fileExists(atPath: rootStagingDir.path))
    }

    @Test("Deferred swap cleanup preserves recovery artifacts when step 9 rollback fails and cleans them on commit")
    func deferredSwapCleanupPreservesRecoveryStateAndCleansOnCommit() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sb-deferred-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let applicationsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let backupDir = root.appendingPathComponent("app-backups", isDirectory: true)
        try fm.createDirectory(at: applicationsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let currentAppURL = applicationsDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let backupAppURL = backupDir.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        let stagingAppURL = HelperDaemonEngine.targetStagingAppURL(for: currentAppURL)
        let stateURL = backupDir.appendingPathComponent("app-swap-state.json")

        try writeMenuBarApp(at: currentAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.10")
        try writeMenuBarApp(at: backupAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.10")
        try writeMenuBarApp(at: stagingAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.11")

        // Step 8 with deferCleanup keeps displaced `.old` bundle and swap state until step 9 finishes.
        try HelperDaemonEngine.swapInstalledApp(
            newAppURL: stagingAppURL,
            currentAppURL: currentAppURL,
            backupAppURL: backupAppURL,
            stateDirectory: backupDir,
            deferCleanup: true
        )
        #expect(fm.fileExists(atPath: stateURL.path))
        let oldAfterSwap = try fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".SingBoxMenuBar.app.old.") }
        #expect(oldAfterSwap.count == 1)

        // Simulate step 9 failing AND restoreAppFromBackup leaving a missing/untrusted live app:
        // cleanupAppSwapArtifacts must NOT drop `.old` or `app-swap-state.json`.
        try fm.removeItem(at: currentAppURL)
        HelperDaemonEngine.cleanupAppSwapArtifacts(currentAppURL: currentAppURL, stateDirectory: backupDir)
        #expect(fm.fileExists(atPath: stateURL.path))
        #expect(fm.fileExists(atPath: oldAfterSwap[0].path))

        // Startup recovery must restore the previous bundle from `.old` and clear state.
        HelperDaemonEngine.recoverInterruptedAppSwapIfNeeded(applicationsDir: applicationsDir, backupDir: backupDir)
        #expect(AppUpdateService.readBundleInfo(atAppURL: currentAppURL)?.shortVersion == "0.6.10")
        #expect(!fm.fileExists(atPath: stateURL.path))
        #expect(!fm.fileExists(atPath: oldAfterSwap[0].path))

        // Now simulate a full commit (step 8 + step 9 succeed): cleanupAppSwapArtifacts removes both.
        try writeMenuBarApp(at: stagingAppURL, bundleID: AppUpdateService.bundleIdentifier, shortVersion: "0.6.11")
        try HelperDaemonEngine.swapInstalledApp(
            newAppURL: stagingAppURL,
            currentAppURL: currentAppURL,
            backupAppURL: backupAppURL,
            stateDirectory: backupDir,
            deferCleanup: true
        )
        #expect(fm.fileExists(atPath: stateURL.path))
        HelperDaemonEngine.cleanupAppSwapArtifacts(currentAppURL: currentAppURL, stateDirectory: backupDir)
        #expect(AppUpdateService.readBundleInfo(atAppURL: currentAppURL)?.shortVersion == "0.6.11")
        #expect(!fm.fileExists(atPath: stateURL.path))
        let remaining = try fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)
        #expect(remaining.map(\.lastPathComponent) == ["SingBoxMenuBar.app"])
    }

    // MARK: - Helper version gating (outdated-daemon upgrade)

    @Test("Helper version: 0.4.4..0.6.14 daemon needs upgrade to bundled 0.6.15; current/newer do not")
    func helperVersionNeedsUpgrade() {
        #expect(HelperConstants.helperVersion == "0.6.15")
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.3.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.3.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.4.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.4.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.4.1"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.4.2"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.4.2"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.4.3"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.4.3"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.4.4"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.4.4"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.5.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.5.0"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.5.1"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.5.1"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.7"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.7"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.8"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.8"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.9"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.9"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.10"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.10"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.11"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.11"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.12"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.12"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.14"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.14"))
        #expect(!HelperConstants.helperNeedsUpgrade(installedVersion: "0.6.15"))
        #expect(!HelperConstants.helperNeedsUpgrade(installedVersion: "v0.6.15"))
        #expect(!HelperConstants.helperNeedsUpgrade(installedVersion: "0.7.0"))
        // Uninstalled daemon is not an "upgrade" candidate.
        #expect(!HelperConstants.helperNeedsUpgrade(installedVersion: nil))
        // Unparseable legacy strings fall back to inequality (still outdated).
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: "legacy"))
        #expect(HelperConstants.helperNeedsUpgrade(installedVersion: ""))
    }

    @Test("Versioned payload names never collide across concurrent revisions")
    func versionedPayloadNames() {
        let first = CloudSyncCoordinator.versionedPayloadName(base: "sing-box-config.sbmbsync", revision: 4)
        let second = CloudSyncCoordinator.versionedPayloadName(base: "sing-box-config.sbmbsync", revision: 4)
        #expect(first != second)
        #expect(first.contains("-r4-"))
        #expect(first.hasSuffix(".sbmbsync"))
    }

    @Test("Helper protocol: install-app-update request validates and round-trips")
    func helperProtocolInstallAppUpdate() throws {
        let request = HelperRequest(
            command: .installAppUpdate,
            stagedAppPath: "/Users/test/Library/Application Support/SingBoxMenuBar/Updates/Staged/SingBoxMenuBar.app",
            stagedDMGPath: "/Users/test/Library/Application Support/SingBoxMenuBar/Updates/release.dmg",
            expectedVersion: "0.5.0"
        )
        #expect(request.validate() == .success(.installAppUpdate))

        let missingPath = HelperRequest(command: .installAppUpdate, expectedVersion: "0.5.0")
        if case .success = missingPath.validate() {
            Issue.record("install-app-update without stagedAppPath must be rejected")
        }

        let data = try HelperWireCodec.encodeLine(request)
        let decoded = try HelperWireCodec.decodeLine(HelperRequest.self, from: data)
        #expect(decoded.stagedAppPath == request.stagedAppPath)
        #expect(decoded.stagedDMGPath == request.stagedDMGPath)
        #expect(decoded.expectedVersion == "0.5.0")

        // Response carries the optional resume/restart flags and stays Codable-compatible
        // when they are absent (old clients / old daemon).
        let response = HelperResponse.success(helperRestarted: true, wasCoreRunning: true)
        let respData = try HelperWireCodec.encodeLine(response)
        let respDecoded = try HelperWireCodec.decodeLine(HelperResponse.self, from: respData)
        #expect(respDecoded.helperRestarted == true)
        #expect(respDecoded.wasCoreRunning == true)

        let legacyJSON = Data(#"{"ok":true}"#.utf8)
        let legacy = try HelperWireCodec.decodeLine(HelperResponse.self, from: legacyJSON)
        #expect(legacy.helperRestarted == nil)
        #expect(legacy.wasCoreRunning == nil)
    }
}
