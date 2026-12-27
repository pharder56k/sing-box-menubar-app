import Foundation
import Testing
@testable import SingBoxCore

@Suite("PanelTheme Settings Persistence")
struct PanelThemeTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.harder.sing-box-menubar.paneltheme.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    @Test("Fresh AppSettings defaults panelTheme to .liquidKinetic")
    func defaultIsLiquidKinetic() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.panelTheme == .liquidKinetic)
    }

    @Test("panelTheme round-trips persistence for all three cases")
    func roundTripPersistence() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        for theme in PanelTheme.allCases {
            settings.panelTheme = theme
            #expect(defaults.string(forKey: "panelTheme") == theme.rawValue)
            #expect(AppSettings(defaults: defaults).panelTheme == theme)
        }
    }

    @Test("Corrupted or unknown raw value falls back to .liquidKinetic")
    func corruptedFallsBackToDefault() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("not-a-real-theme", forKey: "panelTheme")
        #expect(AppSettings(defaults: defaults).panelTheme == .liquidKinetic)

        defaults.set("", forKey: "panelTheme")
        #expect(AppSettings(defaults: defaults).panelTheme == .liquidKinetic)
    }

    @Test("CaseIterable contains all three cases with expected copy")
    func caseIterableAndCopy() {
        #expect(PanelTheme.allCases == [.classic, .liquidKinetic, .tactileHardware])
        #expect(PanelTheme.classic.displayName == "经典精密仪表盘")
        #expect(PanelTheme.classic.shortSubtitle == "深海岩蓝 · 原版精修")
        #expect(PanelTheme.liquidKinetic.displayName == "液态流光台")
        #expect(PanelTheme.liquidKinetic.shortSubtitle == "琉璃分舱 · 变速流光")
        #expect(PanelTheme.tactileHardware.displayName == "精密信号硬件台")
        #expect(PanelTheme.tactileHardware.shortSubtitle == "阳极铝 · 反射液晶 / OLED")
    }

    @Test("Codable round-trip succeeds for every case")
    func codableRoundTrip() throws {
        for theme in PanelTheme.allCases {
            let data = try JSONEncoder().encode(theme)
            let decoded = try JSONDecoder().decode(PanelTheme.self, from: data)
            #expect(decoded == theme)
        }
        // Raw-value string encoding matches what UserDefaults persists.
        let data = try JSONEncoder().encode(PanelTheme.classic)
        #expect(String(decoding: data, as: UTF8.self).contains("classic"))
    }
}
