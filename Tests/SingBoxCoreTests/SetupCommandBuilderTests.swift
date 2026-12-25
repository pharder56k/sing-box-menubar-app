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
