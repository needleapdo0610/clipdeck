import Foundation
import CoreGraphics

/// One recognized text run with its bounding box, in normalized coordinates (origin bottom-left, like Vision).
public struct OCRFragment: Equatable, Sendable {
    public var text: String
    public var box: CGRect
    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// Layout reconstructed from OCR fragments.
public enum TextStructure: Equatable, Sendable {
    /// Paragraphs separated by blank lines; each paragraph keeps its line breaks.
    case paragraphs([[String]])
    /// List items, each with its marker ("•", "1.", ...).
    case list([(marker: String, text: String)])
    /// Rows of cells.
    case table([[String]])

    public static func == (lhs: TextStructure, rhs: TextStructure) -> Bool {
        switch (lhs, rhs) {
        case let (.paragraphs(a), .paragraphs(b)): return a == b
        case let (.list(a), .list(b)): return a.map { $0.marker + $0.text } == b.map { $0.marker + $0.text }
        case let (.table(a), .table(b)): return a == b
        default: return false
        }
    }

    /// Plain text: paragraphs separated by blank lines, list items one per line, table rows tab-separated.
    public var plainText: String {
        switch self {
        case .paragraphs(let paragraphs):
            return paragraphs.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
        case .list(let items):
            return items.map { $0.marker.isEmpty ? $0.text : "\($0.marker) \($0.text)" }.joined(separator: "\n")
        case .table(let rows):
            return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        }
    }

    /// Every text unit that needs translating, in reading order.
    public var units: [String] {
        switch self {
        case .paragraphs(let p): return p.flatMap { $0 }
        case .list(let items): return items.map(\.text)
        case .table(let rows): return rows.flatMap { $0 }
        }
    }

    /// Rebuilds the structure with translated units, in the same order as `units`.
    public func replacingUnits(_ translated: [String]) -> TextStructure {
        var i = 0
        func next(_ fallback: String) -> String {
            defer { i += 1 }
            return i < translated.count ? translated[i] : fallback
        }
        switch self {
        case .paragraphs(let p): return .paragraphs(p.map { $0.map { next($0) } })
        case .list(let items): return .list(items.map { ($0.marker, next($0.text)) })
        case .table(let rows): return .table(rows.map { $0.map { next($0) } })
        }
    }

    public var html: String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        switch self {
        case .paragraphs(let p):
            return p.map { "<p>" + $0.map(esc).joined(separator: "<br>") + "</p>" }.joined()
        case .list(let items):
            return "<ul>" + items.map { "<li>\(esc($0.text))</li>" }.joined() + "</ul>"
        case .table(let rows):
            return "<table border=\"1\">" + rows.map { row in "<tr>" + row.map { "<td>\(esc($0))</td>" }.joined() + "</tr>" }.joined() + "</table>"
        }
    }
}

public enum TranslationStructure {
    /// Groups fragments into rows by vertical overlap, ordered top to bottom, each row left to right.
    public static func rows(_ fragments: [OCRFragment]) -> [[OCRFragment]] {
        let sorted = fragments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.sorted { $0.box.midY > $1.box.midY }
        var rows: [[OCRFragment]] = []
        for fragment in sorted {
            if var last = rows.last, let ref = last.first {
                let overlap = min(ref.box.maxY, fragment.box.maxY) - max(ref.box.minY, fragment.box.minY)
                let minHeight = min(ref.box.height, fragment.box.height)
                if minHeight > 0, overlap > minHeight * 0.5 {
                    last.append(fragment)
                    rows[rows.count - 1] = last
                    continue
                }
            }
            rows.append([fragment])
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    static let listMarker = try! NSRegularExpression(pattern: "^\\s*(•|◦|▪|·|-|–|\\*|\\d{1,2}[.)]|[a-zA-Z][.)])\\s+")

    static func splitMarker(_ text: String) -> (String, String)? {
        let ns = text as NSString
        guard let m = listMarker.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(from: m.range.length))
    }

    /// Reconstructs paragraphs, a list, or a table from OCR fragments.
    public static func reconstruct(_ fragments: [OCRFragment]) -> TextStructure {
        let rows = rows(fragments)
        guard !rows.isEmpty else { return .paragraphs([]) }

        // Table: at least two rows with two or more fragments, and fragment starts align into columns.
        let multi = rows.filter { $0.count >= 2 }
        if multi.count >= 2, multi.count * 2 >= rows.count {
            let starts = multi.flatMap { $0.map { $0.box.minX } }.sorted()
            var columns: [CGFloat] = []
            for x in starts {
                if let last = columns.last, abs(x - last) < 0.04 { continue }
                columns.append(x)
            }
            let columnCount = multi.map(\.count).max() ?? 0
            if columns.count >= 2, columns.count <= columnCount + 1 {
                let table = rows.map { row -> [String] in
                    var cells = Array(repeating: "", count: columns.count)
                    for fragment in row {
                        let index = columns.enumerated().min { abs($0.element - fragment.box.minX) < abs($1.element - fragment.box.minX) }!.offset
                        cells[index] = cells[index].isEmpty ? fragment.text : cells[index] + " " + fragment.text
                    }
                    return cells
                }
                return .table(table)
            }
        }

        // List: most rows start with a marker.
        let lines = rows.map { $0.map(\.text).joined(separator: " ") }
        let marked = lines.filter { splitMarker($0) != nil }.count
        if lines.count >= 2, marked * 2 > lines.count {
            return .list(lines.map { line in
                if let (marker, rest) = splitMarker(line) { return (marker, rest) }
                return ("", line)
            })
        }

        // Paragraphs: split where the vertical gap is clearly larger than the typical line gap.
        var paragraphs: [[String]] = []
        var current: [String] = []
        var gaps: [CGFloat] = []
        for i in 1..<max(rows.count, 1) {
            gaps.append(rows[i - 1][0].box.minY - rows[i][0].box.maxY)
        }
        let sortedGaps = gaps.sorted()
        let typical = sortedGaps.isEmpty ? 0 : sortedGaps[(sortedGaps.count - 1) / 2]
        for (i, line) in lines.enumerated() {
            if i > 0, gaps[i - 1] > max(typical * 1.8, typical + 0.01) {
                paragraphs.append(current)
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty { paragraphs.append(current) }
        return .paragraphs(paragraphs)
    }

    /// Fallback when no geometry is available: paragraphs from blank lines, lists from markers.
    public static func reconstruct(plainText text: String) -> TextStructure {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        // Spreadsheets and web tables copy as tab-separated rows.
        let tabbed = nonEmpty.filter { $0.contains("\t") }
        if nonEmpty.count >= 2, tabbed.count * 2 > nonEmpty.count {
            return .table(nonEmpty.map { $0.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) } })
        }
        let marked = nonEmpty.filter { splitMarker($0) != nil }.count
        if nonEmpty.count >= 2, marked * 2 > nonEmpty.count {
            return .list(nonEmpty.map { line in
                if let (m, rest) = splitMarker(line) { return (m, rest) }
                return ("", line.trimmingCharacters(in: .whitespaces))
            })
        }
        var paragraphs: [[String]] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = []
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return .paragraphs(paragraphs)
    }
}
