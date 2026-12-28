import Foundation

/// What a key press in the title & keywords editor should do.
public enum LabelEditorKey: Equatable, Sendable {
    case save
    case cancel
    case commitToken
    case deleteLastChip
    case passThrough
}

public enum ClipLabels {
    /// Characters that end a keyword: ASCII comma, full-width comma, ideographic comma, and whitespace.
    public static let separators = CharacterSet(charactersIn: ",，、").union(.whitespacesAndNewlines)

    /// Splits user input on commas (ASCII and full-width ，、), and whitespace/newlines. Trims, drops empties,
    /// removes duplicates case-insensitively (keeps first spelling), preserves order.
    public static func parseKeywords(_ text: String) -> [String] {
        normalize(text.components(separatedBy: separators))
    }

    public static func normalize(_ keywords: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in keywords {
            let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty, seen.insert(keyword.lowercased()).inserted else { continue }
            result.append(keyword)
        }
        return result
    }

    /// Splits typed text into finished keywords (followed by a separator) and the unfinished text after the last separator.
    public static func splitFinishedKeywords(_ text: String) -> (finished: [String], pending: String) {
        guard let last = text.rangeOfCharacter(from: separators, options: .backwards) else { return ([], text) }
        return (parseKeywords(String(text[..<last.lowerBound])), String(text[last.upperBound...]))
    }

    /// Trimmed title, or nil when it is empty.
    public static func normalizedTitle(_ title: String?) -> String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// True when the clip's custom title or any keyword contains the query (case- and diacritic-insensitive, works for CJK substrings).
    public static func matchesLabels(_ item: ClipItem, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if let title = item.customTitle, title.range(of: needle, options: options) != nil { return true }
        return item.keywords.contains { $0.range(of: needle, options: options) != nil }
    }

    /// Stable reorder: items whose title/keywords match come first, then the rest in their original order.
    public static func rankLabelMatchesFirst(_ items: [ClipItem], query: String) -> [ClipItem] {
        var matches: [ClipItem] = []
        var others: [ClipItem] = []
        for item in items {
            if matchesLabels(item, query: query) { matches.append(item) } else { others.append(item) }
        }
        return matches + others
    }

    /// Maps a key press in the editor to an action. While an input method is composing, every key belongs to it.
    public static func editorKey(
        keyCode: UInt16,
        isKeywordField: Bool,
        fieldIsEmpty: Bool,
        hasMarkedText: Bool,
        command: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) -> LabelEditorKey {
        if hasMarkedText || command || option || control { return .passThrough }
        switch keyCode {
        case 36, 76: return .save
        case 53: return .cancel
        case 49 where isKeywordField: return .commitToken
        case 51 where isKeywordField && fieldIsEmpty: return .deleteLastChip
        default: return .passThrough
        }
    }
}

extension ClipItem {
    /// The custom title when it has visible text.
    public var displayCustomTitle: String? { ClipLabels.normalizedTitle(customTitle) }

    public var hasLabels: Bool { displayCustomTitle != nil || !keywords.isEmpty }
}
