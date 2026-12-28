import AppKit
import Darwin
import Foundation
import SingBoxCore

enum SetupWizardResult: Sendable {
    case succeeded(String)
    case cancelled
    case failed(String)
}

struct SetupWizardAssets: Sendable {
    let prepareScriptPath: String
    let installScriptPath: String
    let helperBinaryPath: String
    let bundledCorePath: String?
}

@MainActor
final class SetupWizardCoordinator {
    func locateBundledAssets() -> SetupWizardAssets? {
        let fm = FileManager.default
        let bundleURL = Bundle.main.bundleURL
        let resourceURL = Bundle.main.resourceURL
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)

        func firstExisting(_ candidates: [URL]) -> String? {
            for url in candidates {
                if fm.fileExists(atPath: url.path) {
                    return url.path
                }
            }
            return nil
        }

        func firstExecutable(_ candidates: [URL]) -> String? {
            for url in candidates {
                if fm.isExecutableFile(atPath: url.path) {
                    return url.path
                }
            }
            return nil
        }

        var prepareCandidates: [URL] = []
        var installCandidates: [URL] = []
        var helperCandidates: [URL] = []
        var coreCandidates: [URL] = []

        if let resourceURL {
            prepareCandidates.append(resourceURL.appendingPathComponent("scripts/prepare-standalone-config.py"))
            installCandidates.append(resourceURL.appendingPathComponent("scripts/install-daemon.sh"))
            coreCandidates.append(resourceURL.appendingPathComponent("bundled-sing-box"))
        }

        helperCandidates.append(bundleURL.appendingPathComponent("Contents/MacOS/SingBoxHelper"))
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            helperCandidates.append(execDir.appendingPathComponent("SingBoxHelper"))
        }

        // Dev / SwiftPM run fallbacks
        prepareCandidates.append(cwd.appendingPathComponent("scripts/prepare-standalone-config.py"))
        installCandidates.append(cwd.appendingPathComponent("scripts/install-daemon.sh"))
        helperCandidates.append(cwd.appendingPathComponent(".build/release/SingBoxHelper"))
        helperCandidates.append(cwd.appendingPathComponent(".build/debug/SingBoxHelper"))

        guard let preparePath = firstExisting(prepareCandidates),
              let installPath = firstExisting(installCandidates),
              let helperPath = firstExecutable(helperCandidates) else {
            return nil
        }

        let bundledCore = firstExecutable(coreCandidates)
        return SetupWizardAssets(
            prepareScriptPath: preparePath,
            installScriptPath: installPath,
            helperBinaryPath: helperPath,
            bundledCorePath: bundledCore
        )
    }

    /// Runs the one-click macOS native setup wizard:
    /// 1. Lets the user pick an existing `config.json` via `NSOpenPanel`.
    /// 2. Uses bundled offline `sing-box` core if present (or asks the user to pick one if not yet installed).
    /// 3. Invokes a single strictly quoted `osascript` `do shell script ... with administrator privileges` prompt
    ///    (Touch ID / admin password, zero `sudoers`) to migrate config, store Keychain secret, and install LaunchDaemon.
    func runInteractiveSetup() async -> SetupWizardResult {
        guard let assets = locateBundledAssets() else {
            return .failed(L10n.t("wizard.missing_assets"))
        }

        NSApp.activate(ignoringOtherApps: true)

        guard let pickedConfigURL = pickConfigJSON() else {
            return .cancelled
        }

        let installedCorePath = "\(HelperConstants.defaultCoreDir)/bin/sing-box"
        let hasInstalledCore = FileManager.default.isExecutableFile(atPath: installedCorePath)
        var corePathToInstall = assets.bundledCorePath

        if corePathToInstall == nil && !hasInstalledCore {
            guard let pickedCoreURL = pickSingBoxBinary() else {
                return .cancelled
            }
            corePathToInstall = pickedCoreURL.path
        }

        let plan = OneClickSetupPlan(
            prepareScriptPath: assets.prepareScriptPath,
            installScriptPath: assets.installScriptPath,
            sourceConfigPath: pickedConfigURL.path,
            helperBinaryPath: assets.helperBinaryPath,
            coreBinaryPath: corePathToInstall,
            allowedUID: getuid(),
            targetUsername: NSUserName()
        )

        let appleScriptSource: String
        do {
            appleScriptSource = try SetupCommandBuilder.buildAppleScriptSource(plan: plan)
        } catch {
            return .failed(L10n.f("wizard.build_install_cmd_failed", error.localizedDescription))
        }

        return await Task.detached(priority: .userInitiated) {
            Self.executeAppleScriptViaOSAScript(source: appleScriptSource)
        }.value
    }

    /// Upgrades only the installed LaunchDaemon helper binary to the version
    /// bundled in this App (no core binary, no config changes, no Keychain writes).
    /// Runs the bundled `install-daemon.sh --helper-bin ... --allowed-uid ...`
    /// under a single administrator-privileges prompt.
    func runPrivilegedDaemonUpgrade() async -> SetupWizardResult {
        guard let assets = locateBundledAssets() else {
            return .failed(L10n.t("wizard.missing_assets"))
        }

        NSApp.activate(ignoringOtherApps: true)

        let appleScriptSource: String
        do {
            appleScriptSource = try SetupCommandBuilder.buildDaemonUpgradeAppleScriptSource(
                installScriptPath: assets.installScriptPath,
                helperBinaryPath: assets.helperBinaryPath,
                allowedUID: getuid()
            )
        } catch {
            return .failed(L10n.f("wizard.build_upgrade_cmd_failed", error.localizedDescription))
        }

        return await Task.detached(priority: .userInitiated) {
            Self.executeAppleScriptViaOSAScript(source: appleScriptSource)
        }.value
    }

    private func pickConfigJSON() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.t("wizard.pick_config.title")
        panel.message = L10n.t("wizard.pick_config.message")
        panel.prompt = L10n.t("wizard.pick_config.prompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        let defaultDir = ("~/Library/Application Support/GUI.for.SingBox/sing-box" as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: defaultDir) {
            panel.directoryURL = URL(fileURLWithPath: defaultDir, isDirectory: true)
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func pickSingBoxBinary() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.t("wizard.pick_core.title")
        panel.message = L10n.t("wizard.pick_core.message")
        panel.prompt = L10n.t("wizard.pick_core.prompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private nonisolated static func executeAppleScriptViaOSAScript(source: String) -> SetupWizardResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return .failed(L10n.f("wizard.osascript_launch_failed", error.localizedDescription))
        }

        if let data = source.data(using: .utf8) {
            stdinPipe.fileHandleForWriting.write(data)
        }
        try? stdinPipe.fileHandleForWriting.close()

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdoutText = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderrText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus == 0 {
            return .succeeded(stdoutText.isEmpty ? L10n.t("wizard.install_complete") : stdoutText)
        }

        // macOS user-cancelled privilege prompt returns AppleScript error -128.
        if stderrText.contains("(-128)") || stderrText.localizedCaseInsensitiveContains("User canceled") {
            return .cancelled
        }

        let detail = stderrText.isEmpty ? "exit code \(process.terminationStatus)" : stderrText
        return .failed(L10n.f("wizard.install_failed", detail))
    }
}
