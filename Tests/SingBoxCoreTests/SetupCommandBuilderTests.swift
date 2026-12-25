import Foundation
import Testing
@testable import SingBoxCore

@Suite("SetupCommandBuilder Strict Shell & AppleScript Escaping")
struct SetupCommandBuilderTests {
    @Test("POSIX single-quote escaping neutralizes spaces, single quotes, backticks, and subshell expansion")
    func shellSingleQuoteNeutralizesInjection() throws {
        let hostilePath = "/Users/example/project/Bob's $(touch /tmp/pwned) `id` ; rm -rf /config.json"
        let quoted = try SetupCommandBuilder.shellSingleQuote(hostilePath)

        #expect(quoted.hasPrefix("'"))
        #expect(quoted.hasSuffix("'"))
        #expect(quoted.contains("'\\''"))

        // Execute `/bin/sh -c "printf '%s' <quoted>"` to prove POSIX sh treats the entire string strictly as literal data.
        let output = try ProcessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "printf '%s' \(quoted)"]
        )
        #expect(output.exitCode == 0)
        #expect(output.stdout == hostilePath)
    }

    @Test("Builds safe admin shell & AppleScript setup commands with spaces/quotes and rejects unsafe inputs")
    func buildsAdminSetupCommandSafely() throws {
        let plan = OneClickSetupPlan(
            prepareScriptPath: "/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/prepare-standalone-config.py",
            installScriptPath: "/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/install-daemon.sh",
            sourceConfigPath: "/Users/example/project/my's $(whoami) config.json",
            helperBinaryPath: "/Applications/SingBoxMenuBar.app/Contents/MacOS/SingBoxHelper",
            coreBinaryPath: "/Applications/SingBoxMenuBar.app/Contents/Resources/bundled-sing-box",
            allowedUID: 501,
            targetUsername: "example"
        )

        let shellCmd = try SetupCommandBuilder.buildShellCommand(plan: plan)
        #expect(shellCmd.contains("SUDO_UID='501' SUDO_USER='example'"))
        #expect(shellCmd.contains("/usr/bin/python3 '/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/prepare-standalone-config.py' --source '/Users/example/project/my'\\''s $(whoami) config.json' --store-keychain"))
        #expect(shellCmd.contains("/bin/bash '/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/install-daemon.sh' --helper-bin '/Applications/SingBoxMenuBar.app/Contents/MacOS/SingBoxHelper' --allowed-uid '501' --core-bin '/Applications/SingBoxMenuBar.app/Contents/Resources/bundled-sing-box'"))

        let appleScript = try SetupCommandBuilder.buildAppleScriptSource(plan: plan)
        #expect(appleScript.hasPrefix("do shell script \""))
        #expect(appleScript.hasSuffix("\" with administrator privileges"))
        // Backslash in '\'' must be escaped for AppleScript string literal as \\.
        #expect(appleScript.contains("'\\\\''"))

        // Reject relative path.
        let badPathPlan = OneClickSetupPlan(
            prepareScriptPath: "scripts/prepare-standalone-config.py",
            installScriptPath: "/tmp/install.sh",
            sourceConfigPath: "/tmp/config.json",
            helperBinaryPath: "/tmp/helper",
            coreBinaryPath: nil,
            allowedUID: 501,
            targetUsername: "example"
        )
        #expect(throws: SetupCommandBuilderError.self) {
            _ = try SetupCommandBuilder.buildShellCommand(plan: badPathPlan)
        }

        // Reject NUL byte.
        #expect(throws: SetupCommandBuilderError.containsNullByte) {
            _ = try SetupCommandBuilder.shellSingleQuote("/tmp/a\0b")
        }
    }

    @Test("Daemon-upgrade command installs only the helper (no --core-bin) with strict quoting")
    func daemonUpgradeCommandOmitsCoreBin() throws {
        let shellCmd = try SetupCommandBuilder.buildDaemonUpgradeShellCommand(
            installScriptPath: "/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/install-daemon.sh",
            helperBinaryPath: "/Applications/SingBoxMenuBar.app/Contents/MacOS/SingBoxHelper",
            allowedUID: 501
        )
        #expect(shellCmd == "/bin/bash '/Applications/SingBoxMenuBar.app/Contents/Resources/scripts/install-daemon.sh' --helper-bin '/Applications/SingBoxMenuBar.app/Contents/MacOS/SingBoxHelper' --allowed-uid '501'")
        // An in-place daemon upgrade must never touch the managed core/config.
        #expect(!shellCmd.contains("--core-bin"))
        #expect(!shellCmd.contains("prepare-standalone-config"))

        // Hostile paths with spaces/quotes are still single-quote neutralized.
        let hostile = try SetupCommandBuilder.buildDaemonUpgradeShellCommand(
            installScriptPath: "/tmp/Bob's install.sh",
            helperBinaryPath: "/tmp/helper $(id)",
            allowedUID: 501
        )
        #expect(hostile.contains("'/tmp/Bob'\\''s install.sh'"))
        #expect(hostile.contains("'/tmp/helper $(id)'"))

        // AppleScript wrapper: single admin prompt, literal escaped.
        let appleScript = try SetupCommandBuilder.buildDaemonUpgradeAppleScriptSource(
            installScriptPath: "/tmp/install.sh",
            helperBinaryPath: "/tmp/SingBoxHelper",
            allowedUID: 501
        )
        #expect(appleScript.hasPrefix("do shell script \""))
        #expect(appleScript.hasSuffix("\" with administrator privileges"))
        #expect(appleScript.contains("--allowed-uid '501'"))

        // Relative paths are rejected rather than executed.
        #expect(throws: SetupCommandBuilderError.self) {
            _ = try SetupCommandBuilder.buildDaemonUpgradeShellCommand(
                installScriptPath: "scripts/install-daemon.sh",
                helperBinaryPath: "/tmp/SingBoxHelper",
                allowedUID: 501
            )
        }
        #expect(throws: SetupCommandBuilderError.self) {
            _ = try SetupCommandBuilder.buildDaemonUpgradeShellCommand(
                installScriptPath: "/tmp/install.sh",
                helperBinaryPath: "relative/helper",
                allowedUID: 501
            )
        }
    }

    @Test("Rejects shell metacharacters in username")
    func rejectsShellMetacharsInUsername() throws {
        // Reject shell metacharacters in username.
        let badUserPlan = OneClickSetupPlan(
            prepareScriptPath: "/tmp/prepare.py",
            installScriptPath: "/tmp/install.sh",
            sourceConfigPath: "/tmp/config.json",
            helperBinaryPath: "/tmp/helper",
            coreBinaryPath: nil,
            allowedUID: 501,
            targetUsername: "example;id"
        )
        #expect(throws: SetupCommandBuilderError.self) {
            _ = try SetupCommandBuilder.buildShellCommand(plan: badUserPlan)
        }
    }
}
