import Foundation

public enum SearchFilterSuggestion: Equatable, Sendable {
    case kind(ClipKind)
    case sourceApp(bundleID: String, name: String)
    case dateRange(DateRangeFilter)

    public var title: String {
        switch self {
        case .kind(let kind): return kind.displayName
        case .sourceApp(_, let name): return name
        case .dateRange(let range): return range.title
        }
    }
}

public enum SearchSuggestions {
    private static let kindKeywords: [(String, ClipKind)] = [
        ("text", .text), ("code", .code), ("link", .link), ("url", .link),
        ("image", .image), ("gif", .image), ("color", .color), ("file", .file)
    ]
    private static let dateKeywords: [(String, DateRangeFilter)] = [
        ("today", .today), ("week", .last7Days), ("month", .last30Days), ("year", .thisYear),
        ("今天", .today), ("本週", .last7Days), ("本月", .last30Days)
    ]

    /// Filters a search word may stand for: types, then date ranges, then source apps. A word matches
    /// a keyword or app name it starts; Latin words need two letters so one keystroke suggests nothing.
    public static func suggest(for input: String, availableApps: [(bundleID: String, name: String)]) -> [SearchFilterSuggestion] {
        let word = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isASCII = word.unicodeScalars.allSatisfy(\.isASCII)
        guard !word.isEmpty, !isASCII || word.count >= 2 else { return [] }

        var suggestions: [SearchFilterSuggestion] = []
        func add(_ suggestion: SearchFilterSuggestion) {
            if !suggestions.contains(suggestion) { suggestions.append(suggestion) }
        }
        for (keyword, kind) in kindKeywords where keyword.hasPrefix(word) { add(.kind(kind)) }
        for (keyword, range) in dateKeywords where keyword.hasPrefix(word) { add(.dateRange(range)) }
        for app in availableApps {
            let name = app.name.lowercased()
            let nameWords = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." })
            let bundleName = app.bundleID.lowercased().split(separator: ".").last.map(String.init) ?? ""
            if name.hasPrefix(word) || nameWords.contains(where: { $0.hasPrefix(word) }) || bundleName.hasPrefix(word) {
                add(.sourceApp(bundleID: app.bundleID, name: app.name))
            }
        }
        return suggestions
    }

    /// Orders search results: an exact title or keyword match first, then a title or keyword that starts with
    /// the query, then title or content that starts with or contains it, then everything else; newest first within each.
    public static func rank(_ items: [ClipItem], query: String) -> [ClipItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        func score(_ item: ClipItem) -> (label: Int, content: Int) {
            let labels = ([item.customTitle].compactMap { $0 } + item.keywords).map { fold($0) }
            let folded = fold(needle)
            let label = labels.contains(folded) ? 0 : labels.contains(where: { $0.hasPrefix(folded) }) ? 1 : 2
            let fields = [item.title, item.textContent].map { fold($0) }
            let content = fields.contains(where: { $0.hasPrefix(folded) }) ? 0 : fields.contains(where: { $0.contains(folded) }) ? 1 : 2
            return (label, content)
        }
        return items
            .map { (item: $0, score: score($0)) }
            .sorted { lhs, rhs in
                if lhs.score.label != rhs.score.label { return lhs.score.label < rhs.score.label }
                if lhs.score.content != rhs.score.content { return lhs.score.content < rhs.score.content }
                return lhs.item.createdAt > rhs.item.createdAt
            }
            .map(\.item)
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
