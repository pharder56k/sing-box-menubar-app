import Foundation
import Testing
@testable import SingBoxCore

@Suite("ReleaseNotesFormatter")
struct ReleaseNotesFormatterTests {
    @Test("Strips titles, metadata, code fences, details blocks, and license footer")
    func stripsBoilerplateAndDetails() {
        let raw = """
        # SingBoxMenuBar v0.5.2

        - 发布日期：2026-12-28
        - 内置 sing-box 核心：sing-box version 1.14.11

        ## 更新亮点

        - [新功能] **空闲自动升级**：窗口关闭空闲后自动免密替换并重启
        * [修复] 加固守护服务 `launchctl bootstrap` 竞态问题
        • [优化] 多端云同步卡片精简为单按钮智能同步

        <details>
        <summary>完整提交记录</summary>

        ```
        d06d74b feat(update): should be ignored inside details
        a1b2c3d fix(daemon): also ignored inside details
        ```
        </details>

        <details><summary>inline</summary> - [新功能] ignored inline details</details>

        ## 许可说明

        - 本应用内置的 sing-box 核心遵循 GPL-3.0 许可
        - 不应出现在亮点中
        """

        let result = ReleaseNotesFormatter.parse(raw)
        #expect(result.totalCount == 3)
        #expect(result.hasMore == false)
        #expect(result.items == [
            ReleaseNoteItem(kind: .feature, text: "**空闲自动升级**：窗口关闭空闲后自动免密替换并重启"),
            ReleaseNoteItem(kind: .fix, text: "加固守护服务 `launchctl bootstrap` 竞态问题"),
            ReleaseNoteItem(kind: .improvement, text: "多端云同步卡片精简为单按钮智能同步")
        ])
    }

    @Test("Filters engineering noise and cleans legacy git-log commit lines")
    func parsesLegacyCommitLogAndFiltersNoise() {
        let raw = """
        # SingBoxMenuBar v0.5.1

        - 发布日期：2026-12-26
        - 内置 sing-box 核心：sing-box version 1.14.11

        ## 更新内容

        ```
        0529904 chore(homebrew): update cask for v0.5.1
        c37ffcb chore(release): v0.5.1
        91a2b3c fix(tests): stabilize unix socket test timing
        8877665 test(sync): add WebDAV retry test
        4455667 ci(workflow): bump swift toolchain
        1122334 Merge pull request #2 from pharder56k/cloud-sync
        2233445 Merge branch 'main' into feature/ui
        c67d628 feat(ui): add three switchable panel themes
        f9e8d7c fix(daemon): prevent bootstrap race on upgrade
        7654321 refactor(settings): unify bento card spacing
        abcdef1 perf(stream): throttle status stream when hidden
        ```

        ## 许可说明
        GPL-3.0
        """

        let result = ReleaseNotesFormatter.parse(raw, maxItems: 4)
        #expect(result.totalCount == 4)
        #expect(result.hasMore == false)
        #expect(result.items == [
            ReleaseNoteItem(kind: .feature, text: "add three switchable panel themes"),
            ReleaseNoteItem(kind: .fix, text: "prevent bootstrap race on upgrade"),
            ReleaseNoteItem(kind: .improvement, text: "unify bento card spacing"),
            ReleaseNoteItem(kind: .improvement, text: "throttle status stream when hidden")
        ])
    }

    @Test("Respects maxItems cap and sets hasMore and totalCount accurately")
    func enforcesMaxItemsAndHasMore() {
        let raw = """
        ## 更新亮点
        - 新增功能 A
        - 修复问题 B
        - 优化体验 C
        - 支持特性 D
        - 解决异常 E
        - 改进布局 F
        """

        let capped = ReleaseNotesFormatter.parse(raw, maxItems: 4)
        #expect(capped.totalCount == 6)
        #expect(capped.hasMore == true)
        #expect(capped.items.count == 4)
        #expect(capped.items.map(\.kind) == [.feature, .fix, .improvement, .feature])
        #expect(capped.items[0].text == "新增功能 A")
        #expect(capped.items[1].text == "修复问题 B")

        let all = ReleaseNotesFormatter.parse(raw, maxItems: 10)
        #expect(all.totalCount == 6)
        #expect(all.hasMore == false)
        #expect(all.items.count == 6)
    }

    @Test("Drops empty items after prefix cleaning and handles empty input")
    func dropsEmptyCleanedEntries() {
        let raw = """
        - feat(ui):
        - [修复]   
        - c67d628 fix(core):   
        - c67d628 feat(core): valid entry
        """

        let result = ReleaseNotesFormatter.parse(raw)
        #expect(result.totalCount == 1)
        #expect(result.items == [ReleaseNoteItem(kind: .feature, text: "valid entry")])

        let empty = ReleaseNotesFormatter.parse("   \n\n")
        #expect(empty == FormattedReleaseNotes(items: [], hasMore: false, totalCount: 0))
    }

    @Test("ReleaseNoteKind provides concise localized display labels")
    func kindDisplayNames() {
        L10n.withLanguage(.zhHans) {
            #expect(ReleaseNoteKind.feature.displayName == "新功能")
            #expect(ReleaseNoteKind.fix.displayName == "修复")
            #expect(ReleaseNoteKind.improvement.displayName == "优化")
        }
        L10n.withLanguage(.en) {
            #expect(ReleaseNoteKind.feature.displayName == "New")
            #expect(ReleaseNoteKind.fix.displayName == "Fix")
            #expect(ReleaseNoteKind.improvement.displayName == "Improved")
        }
    }
}
