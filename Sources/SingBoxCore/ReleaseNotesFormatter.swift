import Foundation

public enum ReleaseNoteKind: String, Equatable, Sendable {
    case feature
    case fix
    case improvement

    public var displayName: String {
        switch self {
        case .feature: return L10n.t("release_note.feature")
        case .fix: return L10n.t("release_note.fix")
        case .improvement: return L10n.t("release_note.improvement")
        }
    }
}

public struct ReleaseNoteItem: Equatable, Sendable {
    public let kind: ReleaseNoteKind
    public let text: String

    public init(kind: ReleaseNoteKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct FormattedReleaseNotes: Equatable, Sendable {
    public let items: [ReleaseNoteItem]
    public let hasMore: Bool
    public let totalCount: Int

    public init(items: [ReleaseNoteItem], hasMore: Bool, totalCount: Int) {
        self.items = items
        self.hasMore = hasMore
        self.totalCount = totalCount
    }
}

/// Parses raw GitHub Release Markdown (both structured highlight bullets and legacy git-log
/// blocks) into concise, user-facing release highlights with semantic badges.
public enum ReleaseNotesFormatter {
    public static func parse(_ rawMarkdown: String, maxItems: Int = 4) -> FormattedReleaseNotes {
        let normalized = rawMarkdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var allItems: [ReleaseNoteItem] = []
        var inDetailsBlock = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = trimmed.lowercased()

            // Skip <details>...</details> collapsible blocks (e.g. full raw commit logs).
            if inDetailsBlock {
                if lowered.contains("</details>") {
                    inDetailsBlock = false
                }
                continue
            }
            if lowered.hasPrefix("<details") {
                if !lowered.contains("</details>") {
                    inDetailsBlock = true
                }
                continue
            }

            if trimmed.isEmpty {
                continue
            }

            // Stop at the license footer section ("## 许可说明" or "## License").
            if trimmed.hasPrefix("#") {
                if trimmed.contains("许可说明") || lowered.contains("license") {
                    break
                }
                continue
            }

            // Skip Markdown code-fence delimiter lines (keep commit lines inside legacy fences).
            if trimmed.hasPrefix("```") {
                continue
            }

            // Skip release metadata bullets.
            if isMetadataLine(trimmed) {
                continue
            }

            // Recognize Markdown bullet items or raw git-log commit lines.
            guard let extracted = extractCandidateContent(from: trimmed) else {
                continue
            }

            // Filter pure engineering noise.
            if isEngineeringNoise(extracted) {
                continue
            }

            if let item = classifyAndClean(extracted) {
                allItems.append(item)
            }
        }

        let limit = max(0, maxItems)
        let capped = Array(allItems.prefix(limit))
        return FormattedReleaseNotes(
            items: capped,
            hasMore: allItems.count > limit,
            totalCount: allItems.count
        )
    }

    private static func isMetadataLine(_ trimmed: String) -> Bool {
        let stripped = stripLeadingBullet(trimmed) ?? trimmed
        return stripped.hasPrefix("发布日期：")
            || stripped.hasPrefix("发布日期:")
            || stripped.hasPrefix("内置 sing-box 核心：")
            || stripped.hasPrefix("内置 sing-box 核心:")
    }

    private static func stripLeadingBullet(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "• "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func extractCandidateContent(from trimmed: String) -> String? {
        if let bulletBody = stripLeadingBullet(trimmed) {
            return bulletBody.isEmpty ? nil : bulletBody
        }
        if let commitBody = stripLeadingCommitHash(trimmed) {
            return commitBody.isEmpty ? nil : commitBody
        }
        return nil
    }

    /// Strips a leading 7–40 lowercase/uppercase hex commit hash followed by whitespace.
    private static func stripLeadingCommitHash(_ text: String) -> String? {
        guard let spaceIdx = text.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
            return nil
        }
        let token = text[..<spaceIdx]
        guard token.count >= 7 && token.count <= 40,
              token.unicodeScalars.allSatisfy({ isHexScalar($0) }) else {
            return nil
        }
        let remainder = text[spaceIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? nil : remainder
    }

    private static func isHexScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66:
            return true
        default:
            return false
        }
    }

    private static func isEngineeringNoise(_ raw: String) -> Bool {
        let body = stripLeadingCommitHash(raw) ?? raw
        let lowered = body.lowercased()
        let noisePrefixes = [
            "chore(release)",
            "chore(homebrew)",
            "fix(tests)",
            "fix(test)",
            "test(",
            "test:",
            "ci(",
            "ci:",
            "merge pull request",
            "merge branch"
        ]
        return noisePrefixes.contains { lowered.hasPrefix($0) }
    }

    private static func classifyAndClean(_ raw: String) -> ReleaseNoteItem? {
        // Also strip a commit hash when a bullet item wraps a commit line (e.g. "- c67d628 feat(ui): ...").
        var text = stripLeadingCommitHash(raw) ?? raw

        // 1. Conventional commit prefix: type(scope)!: subject
        if let (kind, cleaned) = parseConventionalPrefix(text) {
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : ReleaseNoteItem(kind: kind, text: trimmed)
        }

        // 2. Explicit Chinese or English bracket/colon tags
        let explicitTags: [(prefixes: [String], kind: ReleaseNoteKind)] = [
            (["[新功能]", "【新功能】", "新功能：", "新功能:", "**新功能**：", "**新功能**:", "[Feature]", "[New]"], .feature),
            (["[修复]", "【修复】", "修复：", "修复:", "**修复**：", "**修复**:", "[Fix]", "[Bugfix]"], .fix),
            (["[优化]", "【优化】", "优化：", "优化:", "**优化**：", "**优化**:", "[Improvement]", "[Improved]"], .improvement)
        ]
        for group in explicitTags {
            for prefix in group.prefixes where text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : ReleaseNoteItem(kind: group.kind, text: text)
            }
        }

        // 3. Semantic Chinese keyword inference (preserves natural sentence text).
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let plainLead = trimmed.replacingOccurrences(of: "**", with: "")
        if plainLead.hasPrefix("新增") || plainLead.hasPrefix("支持") || plainLead.hasPrefix("新功能") {
            return ReleaseNoteItem(kind: .feature, text: trimmed)
        }
        if plainLead.hasPrefix("修复") || plainLead.hasPrefix("解决") || plainLead.hasPrefix("加固") {
            return ReleaseNoteItem(kind: .fix, text: trimmed)
        }
        return ReleaseNoteItem(kind: .improvement, text: trimmed)
    }

    private static func parseConventionalPrefix(_ text: String) -> (ReleaseNoteKind, String)? {
        guard let colonIdx = text.firstIndex(of: ":") else { return nil }
        let prefix = String(text[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, prefix.count <= 48 else { return nil }

        // Split out optional scope "(...)" and breaking-change "!"
        var typePart = prefix
        if typePart.hasSuffix("!") {
            typePart.removeLast()
        }
        if let openParen = typePart.firstIndex(of: "(") {
            guard typePart.hasSuffix(")") else { return nil }
            typePart = String(typePart[..<openParen])
        }

        let kind: ReleaseNoteKind
        switch typePart.lowercased() {
        case "feat":
            kind = .feature
        case "fix", "revert":
            kind = .fix
        case "perf", "refactor", "style", "docs", "chore", "build":
            kind = .improvement
        default:
            return nil
        }

        let afterColon = text[text.index(after: colonIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (kind, afterColon)
    }
}
