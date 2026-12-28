import Foundation
import Testing
@testable import SingBoxCore

@Suite("AutoUpdatePolicy & AppSettings Auto-Update Preferences")
struct AutoUpdatePolicyTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.harder.sing-box-menubar.autoupdate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    private func makeContext(
        autoInstallEnabled: Bool = true,
        hasUpdate: Bool = true,
        targetVersion: String? = "0.6.0",
        isBusy: Bool = false,
        isPanelVisible: Bool = false,
        isSettingsVisible: Bool = false,
        isHelperReady: Bool = true,
        hasExternalConflict: Bool = false,
        failedVersionInSession: String? = nil
    ) -> AutoUpdateEligibilityContext {
        AutoUpdateEligibilityContext(
            autoInstallEnabled: autoInstallEnabled,
            hasUpdate: hasUpdate,
            targetVersion: targetVersion,
            isBusy: isBusy,
            isPanelVisible: isPanelVisible,
            isSettingsVisible: isSettingsVisible,
            isHelperReady: isHelperReady,
            hasExternalConflict: hasExternalConflict,
            failedVersionInSession: failedVersionInSession
        )
    }

    // MARK: - AppSettings defaults & persistence

    @Test("Fresh AppSettings defaults both auto-update switches to false")
    func settingsDefaultsAreFalse() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.appAutoInstallEnabled == false)
        #expect(settings.coreAutoUpdateEnabled == false)
    }

    @Test("appAutoInstallEnabled and coreAutoUpdateEnabled round-trip cleanly")
    func settingsRoundTrip() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.appAutoInstallEnabled = true
        settings.coreAutoUpdateEnabled = true

        #expect(defaults.bool(forKey: "appAutoInstallEnabled") == true)
        #expect(defaults.bool(forKey: "coreAutoUpdateEnabled") == true)

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.appAutoInstallEnabled == true)
        #expect(reloaded.coreAutoUpdateEnabled == true)

        reloaded.appAutoInstallEnabled = false
        reloaded.coreAutoUpdateEnabled = false
        #expect(AppSettings(defaults: defaults).appAutoInstallEnabled == false)
        #expect(AppSettings(defaults: defaults).coreAutoUpdateEnabled == false)
    }

    // MARK: - Helper version capability boundary

    @Test("helperSupportsSelfInstall enforces semantic version >= 0.4.0")
    func helperSupportsSelfInstallBoundaries() {
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: nil) == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "") == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "   ") == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "not-a-version") == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "0.3.0") == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "0.3.9") == false)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "0.4.0-beta.1") == false)

        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "0.4.0") == true)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "v0.4.0") == true)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "0.5.1") == true)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: " 0.5.1 ") == true)
        #expect(AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: "1.0.0") == true)
    }

    // MARK: - App auto-install policy (all 6 decisions)

    @Test("evaluateAppAutoInstall returns all 6 expected states and honors priority")
    func appAutoInstallAllSixStates() {
        // 1. disabled
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(autoInstallEnabled: false)) == .disabled
        )

        // 2. noUpdate (flag false, nil version, whitespace-only version)
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(hasUpdate: false)) == .noUpdate
        )
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(targetVersion: nil)) == .noUpdate
        )
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(targetVersion: "   ")) == .noUpdate
        )

        // 3. circuitBroken (takes precedence over helper unavailable & UI busy)
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(
                makeContext(
                    targetVersion: " 0.6.0 ",
                    isBusy: true,
                    isPanelVisible: true,
                    isHelperReady: false,
                    failedVersionInSession: "0.6.0"
                )
            ) == .circuitBroken(version: "0.6.0")
        )
        // Different failed version does NOT break newer target version
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(
                makeContext(targetVersion: "0.6.1", failedVersionInSession: "0.6.0")
            ) == .proceed(version: "0.6.1")
        )

        // 4. blockedHelperUnavailable (takes precedence over deferredUntilIdle)
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(
                makeContext(isPanelVisible: true, isHelperReady: false)
            ) == .blockedHelperUnavailable
        )

        // 5. deferredUntilIdle (busy, panel open, or settings open)
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(isBusy: true)) == .deferredUntilIdle(version: "0.6.0")
        )
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(isPanelVisible: true)) == .deferredUntilIdle(version: "0.6.0")
        )
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(makeContext(isSettingsVisible: true)) == .deferredUntilIdle(version: "0.6.0")
        )

        // 6. proceed (even when external core conflict exists; app bundle replacement is independent)
        #expect(
            AutoUpdatePolicy.evaluateAppAutoInstall(
                makeContext(targetVersion: " 0.6.0 ", hasExternalConflict: true)
            ) == .proceed(version: "0.6.0")
        )
    }

    // MARK: - Core auto-update policy (all 7 decisions)

    @Test("evaluateCoreAutoUpdate returns all 7 expected states including external conflict")
    func coreAutoUpdateAllSevenStates() {
        // 1. disabled
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(autoInstallEnabled: false, targetVersion: "v1.12.0")
            ) == .disabled
        )

        // 2. noUpdate
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(hasUpdate: false, targetVersion: "v1.12.0")
            ) == .noUpdate
        )
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "  ")
            ) == .noUpdate
        )

        // 3. circuitBroken
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(
                    targetVersion: "v1.12.0",
                    isHelperReady: false,
                    hasExternalConflict: true,
                    failedVersionInSession: "v1.12.0"
                )
            ) == .circuitBroken(version: "v1.12.0")
        )

        // 4. blockedHelperUnavailable (takes precedence over external conflict)
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "v1.12.0", isHelperReady: false, hasExternalConflict: true)
            ) == .blockedHelperUnavailable
        )

        // 5. blockedExternalConflict (takes precedence over deferredUntilIdle)
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "v1.12.0", isPanelVisible: true, hasExternalConflict: true)
            ) == .blockedExternalConflict
        )

        // 6. deferredUntilIdle
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "v1.12.0", isBusy: true)
            ) == .deferredUntilIdle(version: "v1.12.0")
        )
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "v1.12.0", isPanelVisible: true)
            ) == .deferredUntilIdle(version: "v1.12.0")
        )
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: "v1.12.0", isSettingsVisible: true)
            ) == .deferredUntilIdle(version: "v1.12.0")
        )

        // 7. proceed
        #expect(
            AutoUpdatePolicy.evaluateCoreAutoUpdate(
                makeContext(targetVersion: " v1.12.0 ")
            ) == .proceed(version: "v1.12.0")
        )
    }
}
