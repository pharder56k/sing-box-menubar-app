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
            return .failed("未在应用包内找到完整安装脚本或 SingBoxHelper，请使用 ./scripts/package-app.sh 重新打包。")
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
            return .failed("构造安装命令失败：\(error.localizedDescription)")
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
            return .failed("未在应用包内找到完整安装脚本或 SingBoxHelper，请使用 ./scripts/package-app.sh 重新打包。")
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
            return .failed("构造守护服务升级命令失败：\(error.localizedDescription)")
        }

        return await Task.detached(priority: .userInitiated) {
            Self.executeAppleScriptViaOSAScript(source: appleScriptSource)
        }.value
    }

    private func pickConfigJSON() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择现有 sing-box 配置文件"
        panel.message = "请选择一份现有 config.json（仅只读读取，不会修改原文件；将自动生成独立托管配置与随机 Keychain 密钥）"
        panel.prompt = "选择配置"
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
        panel.title = "选择 sing-box 核心二进制"
        panel.message = "当前安装包未内嵌离线 sing-box 核心，请选择本机 arm64 sing-box 可执行文件（安装后将自动托管至独立目录）"
        panel.prompt = "选择核心"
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
            return .failed("无法启动管理员授权向导（osascript）：\(error.localizedDescription)")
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
            return .succeeded(stdoutText.isEmpty ? "托管环境安装完成" : stdoutText)
        }

        // macOS user-cancelled privilege prompt returns AppleScript error -128.
        if stderrText.contains("(-128)") || stderrText.localizedCaseInsensitiveContains("User canceled") {
            return .cancelled
        }

        let detail = stderrText.isEmpty ? "exit code \(process.terminationStatus)" : stderrText
        return .failed("一键安装失败：\(detail)")
    }
}
