import Foundation
import Testing
@testable import SingBoxCore

@Suite("Localization & L10n Gate", .serialized)
struct LocalizationTests {
    private static let placeholderRegex: NSRegularExpression = {
        // Matches standard Objective-C / printf format specifiers including optional positional index (e.g. %1$@),
        // flags, width, precision, length modifier, and conversion specifier, plus literal %%.
        let pattern = #"%(?:\d+\$)?[-+# 0']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAF%]"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    private func loadStringsTable(forLanguageCode code: String) throws -> [String: String] {
        let url = try #require(
            L10n.stringsFileURL(forLanguageCode: code),
            "Could not locate \(code).lproj/Localizable.strings in resource bundles"
        )
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        )
        return try #require(
            plist as? [String: String],
            "\(code).lproj/Localizable.strings did not decode as [String: String]"
        )
    }

    private func normalizedPlaceholderTypes(in value: String) -> [String] {
        let ns = value as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = Self.placeholderRegex.matches(in: value, options: [], range: range)

        var indexed: [Int: String] = [:]
        var nextSequential = 1
        for match in matches {
            let token = ns.substring(with: match.range)
            if token == "%%" { continue }
            let withoutPercent = String(token.dropFirst())
            if let dollarIdx = withoutPercent.firstIndex(of: "$"),
               let pos = Int(withoutPercent[..<dollarIdx]) {
                let spec = String(withoutPercent[withoutPercent.index(after: dollarIdx)...])
                indexed[pos] = spec
            } else {
                indexed[nextSequential] = withoutPercent
            }
            nextSequential += 1
        }

        return indexed.keys.sorted().compactMap { indexed[$0] }
    }

    @Test("Both zh-Hans and en Localizable.strings parse cleanly with zero empty keys or values")
    func bothStringsFilesParseWithoutEmptyValues() throws {
        for code in ["zh-Hans", "en"] {
            let table = try loadStringsTable(forLanguageCode: code)
            #expect(!table.isEmpty, "\(code) Localizable.strings must not be empty")
            for (key, value) in table {
                #expect(!key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty key found in \(code)")
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty value for key '\(key)' in \(code)")
            }
        }
    }

    @Test("zh-Hans and en key sets match 100% with zero missing or orphan keys")
    func zhHansAndEnKeysMatch100Percent() throws {
        let zh = try loadStringsTable(forLanguageCode: "zh-Hans")
        let en = try loadStringsTable(forLanguageCode: "en")

        let zhKeys = Set(zh.keys)
        let enKeys = Set(en.keys)

        let missingInEn = zhKeys.subtracting(enKeys).sorted()
        let missingInZh = enKeys.subtracting(zhKeys).sorted()

        #expect(missingInEn.isEmpty, "Keys present in zh-Hans but missing in en: \(missingInEn)")
        #expect(missingInZh.isEmpty, "Keys present in en but missing in zh-Hans: \(missingInZh)")
        #expect(zhKeys == enKeys)
    }

    @Test("Every key has identical format placeholder count and types across zh-Hans and en")
    func placeholderParityAcrossAllKeys() throws {
        let zh = try loadStringsTable(forLanguageCode: "zh-Hans")
        let en = try loadStringsTable(forLanguageCode: "en")

        for key in zh.keys.sorted() {
            guard let zhVal = zh[key], let enVal = en[key] else { continue }
            let zhPlaceholders = normalizedPlaceholderTypes(in: zhVal)
            let enPlaceholders = normalizedPlaceholderTypes(in: enVal)
            #expect(
                zhPlaceholders == enPlaceholders,
                "Placeholder mismatch for '\(key)': zh-Hans=\(zhPlaceholders) vs en=\(enPlaceholders)"
            )
        }
    }

    @Test("AppLanguage.resolveSystemCode resolves Chinese preferred languages to zh-Hans and all others to en")
    func systemLanguageResolutionRules() {
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["zh-Hans-CN", "en-US"]) == "zh-Hans")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["zh-Hant-TW"]) == "zh-Hans")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["zh"]) == "zh-Hans")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["ZH-SG"]) == "zh-Hans")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["en-US", "zh-Hans-CN"]) == "en")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["en-CN", "zh-Hans-CN"]) == "en")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["ja-JP"]) == "en")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: ["fr-FR"]) == "en")
        #expect(AppLanguage.resolveSystemCode(preferredLanguages: []) == "en")
    }

    @Test("Runtime L10n.setLanguage switches translations and keeps native language names invariant")
    func runtimeLanguageSwitching() {
        let previous = L10n.currentLanguage
        defer { L10n.setLanguage(previous) }

        L10n.setLanguage(.zhHans)
        #expect(L10n.currentLanguage == .zhHans)
        #expect(L10n.effectiveCode == "zh-Hans")
        #expect(L10n.t("settings.tab.general") == "外观与面板")
        #expect(L10n.t("mode.short.rule") == "规则")
        #expect(L10n.f("settings.core.show_steps", 4) == "查看执行步骤（4 条）")
        #expect(L10n.f("update_progress.downloading", 42) == "正在下载 42%")
        #expect(AppLanguage.system.displayName == "跟随系统")
        #expect(AppLanguage.zhHans.displayName == "简体中文")
        #expect(AppLanguage.en.displayName == "English")

        L10n.setLanguage(.en)
        #expect(L10n.currentLanguage == .en)
        #expect(L10n.effectiveCode == "en")
        #expect(L10n.t("settings.tab.general") == "Appearance")
        #expect(L10n.t("mode.short.rule") == "Rule")
        #expect(L10n.f("settings.core.show_steps", 4) == "Show Steps (4)")
        #expect(L10n.f("update_progress.downloading", 42) == "Downloading 42%")
        #expect(AppLanguage.system.displayName == "System")
        // Self-names must stay in their native language so users can always switch back.
        #expect(AppLanguage.zhHans.displayName == "简体中文")
        #expect(AppLanguage.en.displayName == "English")

        // Verify positional reordering works cleanly in English (e.g. app_state.sync.pulled_parts).
        #expect(
            L10n.f("app_state.sync.pulled_parts", "MacStudio", "app preferences", 7)
                == "Synced app preferences from \"MacStudio\" (Rev #7)"
        )

        L10n.setLanguage(.system)
        #expect(L10n.currentLanguage == .system)
        #expect(L10n.effectiveCode == AppLanguage.resolveSystemCode())
    }

    @Test("AppSettings and SyncAppProfileSnapshot persist appLanguage with 100% backward-compatible decoding")
    func settingsPersistenceAndLegacyJsonDecoding() throws {
        let suiteName = "com.harder.sing-box-menubar.l10n.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is .system
        let settings = AppSettings(defaults: defaults)
        #expect(settings.appLanguage == .system)

        // Round-trip persistence for every case
        for lang in AppLanguage.allCases {
            settings.appLanguage = lang
            #expect(defaults.string(forKey: "appLanguage") == lang.rawValue)
            #expect(AppSettings(defaults: defaults).appLanguage == lang)
        }

        // Corrupt raw value falls back safely to .system
        defaults.set("fr-CA", forKey: "appLanguage")
        #expect(AppSettings(defaults: defaults).appLanguage == .system)

        // Legacy SyncAppProfileSnapshot JSON without appLanguage decodes cleanly as .system
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "appearanceMode": "dark",
          "panelTheme": "classic",
          "showMenuBarSpeed": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(
            SyncAppProfileSnapshot.self,
            from: Data(legacyJSON.utf8)
        )
        #expect(decodedLegacy.appLanguage == .system)
        #expect(decodedLegacy.appearanceMode == .dark)
        #expect(decodedLegacy.panelTheme == .classic)

        // Export and apply preserve appLanguage
        settings.appLanguage = .en
        let exported = settings.exportSyncAppProfile()
        #expect(exported.appLanguage == .en)

        let suiteName2 = "com.harder.sing-box-menubar.l10n2.\(UUID().uuidString)"
        let defaults2 = UserDefaults(suiteName: suiteName2)!
        defer { defaults2.removePersistentDomain(forName: suiteName2) }
        let settings2 = AppSettings(defaults: defaults2)
        settings2.applySyncAppProfile(exported)
        #expect(settings2.appLanguage == .en)
    }
}
