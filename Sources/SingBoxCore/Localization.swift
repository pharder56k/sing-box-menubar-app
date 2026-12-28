import Foundation

private final class LocalizationBundleLocator: NSObject {}

/// Thread-safe (`Sendable`) bilingual localization engine (`zh-Hans` / `en`)
/// supporting instant zero-restart language switching across `.app` bundles,
/// `swift run`, `swift test`, and the standalone `SingBoxHelper` daemon.
public enum L10n: Sendable {
    private static let stateLock = NSLock()
    private nonisolated(unsafe) static var storedLanguage: AppLanguage = .system
    private nonisolated(unsafe) static var cachedBundles: [String: Bundle] = [:]

    @TaskLocal
    private static var taskLanguageOverride: AppLanguage?

    private static let missingSentinel = "__SINGBOX_L10N_MISSING__"
    private static let swiftPMResourceBundleName = "SingBoxMenuBar_SingBoxCore.bundle"

    public static func setLanguage(_ language: AppLanguage) {
        stateLock.lock()
        storedLanguage = language
        stateLock.unlock()
    }

    public static var currentLanguage: AppLanguage {
        if let override = taskLanguageOverride {
            return override
        }
        stateLock.lock()
        let lang = storedLanguage
        stateLock.unlock()
        return lang
    }

    /// Resolved BCP-47 language code: strictly `"zh-Hans"` or `"en"`.
    public static var effectiveCode: String {
        currentLanguage.resolvedCode()
    }

    /// Effective `Locale` matching `effectiveCode` for date/number/format localization.
    public static var effectiveLocale: Locale {
        locale(forLanguageCode: effectiveCode)
    }

    public static func locale(forLanguageCode code: String) -> Locale {
        Locale(identifier: code == "zh-Hans" ? "zh_CN" : "en_US")
    }

    /// Scoped task-local language override so concurrent unit tests can assert both
    /// languages deterministically without mutating global process state.
    public static func withLanguage<T>(_ language: AppLanguage, perform body: () throws -> T) rethrows -> T {
        try $taskLanguageOverride.withValue(language, operation: body)
    }

    public nonisolated(nonsending) static func withLanguage<T>(
        _ language: AppLanguage,
        perform body: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        try await $taskLanguageOverride.withValue(language, operation: body)
    }

    public static func t(_ key: String) -> String {
        t(key, languageCode: effectiveCode)
    }

    public static func t(_ key: String, languageCode: String) -> String {
        if let bundle = bundle(forLanguageCode: languageCode) {
            let value = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if value != missingSentinel {
                return value
            }
        }
        if languageCode != "zh-Hans", let fallback = bundle(forLanguageCode: "zh-Hans") {
            let value = fallback.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if value != missingSentinel {
                return value
            }
        }
        return key
    }

    public static func f(_ key: String, _ args: CVarArg...) -> String {
        let format = t(key)
        return String(format: format, locale: effectiveLocale, arguments: args)
    }

    public static func f(_ key: String, languageCode: String, _ args: CVarArg...) -> String {
        let format = t(key, languageCode: languageCode)
        return String(format: format, locale: locale(forLanguageCode: languageCode), arguments: args)
    }

    /// Returns the resolved `Localizable.strings` file URL for the given language code, if found.
    public static func stringsFileURL(forLanguageCode code: String) -> URL? {
        bundle(forLanguageCode: code)?.url(forResource: "Localizable", withExtension: "strings")
    }

    private static func bundle(forLanguageCode code: String) -> Bundle? {
        stateLock.lock()
        if let cached = cachedBundles[code] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let resolved = locateLanguageBundle(code: code)
        if let resolved {
            stateLock.lock()
            cachedBundles[code] = resolved
            stateLock.unlock()
        }
        return resolved
    }

    private static func locateLanguageBundle(code: String) -> Bundle? {
        // 1. Packaged .app bundle: Contents/Resources/<code>.lproj
        if let mainResources = Bundle.main.resourceURL {
            if let lproj = lprojBundle(in: mainResources, code: code) {
                return lproj
            }
            // 2. Packaged .app bundle: Contents/Resources/SingBoxMenuBar_SingBoxCore.bundle
            let nested = mainResources.appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
            if let lproj = lprojBundle(inResourceBundleURL: nested, code: code) {
                return lproj
            }
        }

        // 3. Top-level Bundle.main sibling SingBoxMenuBar_SingBoxCore.bundle
        let topLevel = Bundle.main.bundleURL.appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
        if let lproj = lprojBundle(inResourceBundleURL: topLevel, code: code) {
            return lproj
        }

        // 4. Executable directory sibling SingBoxMenuBar_SingBoxCore.bundle (swift run / CLI)
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            if let lproj = lprojBundle(in: execDir, code: code) {
                return lproj
            }
            let execSibling = execDir.appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
            if let lproj = lprojBundle(inResourceBundleURL: execSibling, code: code) {
                return lproj
            }
        }

        // 5. Loaded bundles & their parent directories (swift test .xctest sibling)
        let locatorBundle = Bundle(for: LocalizationBundleLocator.self)
        var candidateBundles: [Bundle] = [locatorBundle]
        candidateBundles.append(contentsOf: Bundle.allBundles)
        for candidate in candidateBundles {
            if let resURL = candidate.resourceURL {
                if let lproj = lprojBundle(in: resURL, code: code) {
                    return lproj
                }
                let nested = resURL.appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
                if let lproj = lprojBundle(inResourceBundleURL: nested, code: code) {
                    return lproj
                }
            }
            let parentSibling = candidate.bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
            if let lproj = lprojBundle(inResourceBundleURL: parentSibling, code: code) {
                return lproj
            }
        }

        // 6. Standalone installed SingBoxHelper daemon reading from installed .app Resources
        let installedAppResources = URL(
            fileURLWithPath: "/Applications/SingBoxMenuBar.app/Contents/Resources",
            isDirectory: true
        )
        if let lproj = lprojBundle(in: installedAppResources, code: code) {
            return lproj
        }

        // 7. SwiftPM Bundle.module fallback (only when its bundle path actually exists on disk,
        //    never triggering fatalError in standalone binaries deployed to other machines).
        if let swiftPMBundle = safeSwiftPMModuleBundle(),
           let lproj = lprojBundle(inResourceBundleURL: swiftPMBundle.bundleURL, code: code) {
            return lproj
        }

        return nil
    }

    private static func safeSwiftPMModuleBundle() -> Bundle? {
        #if SWIFT_PACKAGE
        // Verify Bundle.module's known locations before invoking it so standalone helper
        // binaries never hit SwiftPM's fatalError when relocated without build artifacts.
        let mainCandidate = Bundle.main.bundleURL
            .appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
        if FileManager.default.fileExists(atPath: mainCandidate.path) {
            return Bundle(url: mainCandidate)
        }
        // Check Bundle.module safely only when running inside a SwiftPM build tree.
        let execPath = Bundle.main.executablePath ?? ""
        if execPath.contains("/.build/") || execPath.contains("swiftpm-testing-helper") || execPath.contains("xctest") {
            return Bundle.module
        }
        return nil
        #else
        return nil
        #endif
    }

    private static func lprojBundle(in directory: URL, code: String) -> Bundle? {
        let candidate = directory.appendingPathComponent("\(code).lproj", isDirectory: true)
        let stringsFile = candidate.appendingPathComponent("Localizable.strings")
        guard FileManager.default.fileExists(atPath: stringsFile.path) else {
            return nil
        }
        return Bundle(url: candidate)
    }

    private static func lprojBundle(inResourceBundleURL bundleURL: URL, code: String) -> Bundle? {
        guard FileManager.default.fileExists(atPath: bundleURL.path),
              let resourceBundle = Bundle(url: bundleURL) else {
            return nil
        }
        if let path = resourceBundle.path(forResource: code, ofType: "lproj"),
           let lproj = Bundle(path: path),
           lproj.url(forResource: "Localizable", withExtension: "strings") != nil {
            return lproj
        }
        if let resURL = resourceBundle.resourceURL,
           let lproj = lprojBundle(in: resURL, code: code) {
            return lproj
        }
        return lprojBundle(in: bundleURL, code: code)
    }
}
