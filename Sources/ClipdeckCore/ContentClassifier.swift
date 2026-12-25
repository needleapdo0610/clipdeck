import Foundation

public struct ColorValue: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public var hexString: String {
        let r = Int(round(min(max(red, 0), 1) * 255))
        let g = Int(round(min(max(green, 0), 1) * 255))
        let b = Int(round(min(max(blue, 0), 1) * 255))
        let a = Int(round(min(max(alpha, 0), 1) * 255))
        if a < 255 {
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        let r = Int(round(min(max(red, 0), 1) * 255))
        let g = Int(round(min(max(green, 0), 1) * 255))
        let b = Int(round(min(max(blue, 0), 1) * 255))
        if alpha < 0.999 {
            return String(format: "rgba(%d, %d, %d, %.2f)", r, g, b, alpha)
        }
        return "rgb(\(r), \(g), \(b))"
    }
}

public enum ColorParser {
    public static func parse(_ raw: String) -> ColorValue? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return nil }

        if trimmed.hasPrefix("#") {
            return parseHex(String(trimmed.dropFirst()))
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(") {
            return parseRGB(lower)
        }
        if lower.hasPrefix("hsl(") || lower.hasPrefix("hsla(") {
            return parseHSL(lower)
        }
        return nil
    }

    private static func parseHex(_ hex: String) -> ColorValue? {
        guard hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        switch hex.count {
        case 3:
            let chars = Array(hex)
            let expanded = "\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
            return parseHex(expanded)
        case 6:
            guard let val = UInt64(hex, radix: 16) else { return nil }
            return ColorValue(
                red: Double((val >> 16) & 0xFF) / 255.0,
                green: Double((val >> 8) & 0xFF) / 255.0,
                blue: Double(val & 0xFF) / 255.0,
                alpha: 1.0
            )
        case 8:
            guard let val = UInt64(hex, radix: 16) else { return nil }
            return ColorValue(
                red: Double((val >> 24) & 0xFF) / 255.0,
                green: Double((val >> 16) & 0xFF) / 255.0,
                blue: Double((val >> 8) & 0xFF) / 255.0,
                alpha: Double(val & 0xFF) / 255.0
            )
        default:
            return nil
        }
    }

    private static func parseRGB(_ input: String) -> ColorValue? {
        guard let open = input.firstIndex(of: "("),
              let close = input.lastIndex(of: ")"),
              open < close else { return nil }
        let inner = input[input.index(after: open)..<close]
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 || parts.count == 4,
              let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]),
              r >= 0, r <= 255, g >= 0, g <= 255, b >= 0, b <= 255 else { return nil }
        var a = 1.0
        if parts.count == 4 {
            guard let parsedA = Double(parts[3]), parsedA >= 0, parsedA <= 1 else { return nil }
            a = parsedA
        }
        return ColorValue(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    private static func parseHSL(_ input: String) -> ColorValue? {
        guard let open = input.firstIndex(of: "("),
              let close = input.lastIndex(of: ")"),
              open < close else { return nil }
        let inner = input[input.index(after: open)..<close]
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard let hDeg = Double(parts[0].replacingOccurrences(of: "deg", with: "")),
              parts[1].hasSuffix("%"), parts[2].hasSuffix("%"),
              let sPct = Double(parts[1].dropLast()),
              let lPct = Double(parts[2].dropLast()),
              sPct >= 0, sPct <= 100, lPct >= 0, lPct <= 100 else { return nil }
        var a = 1.0
        if parts.count == 4 {
            guard let parsedA = Double(parts[3]), parsedA >= 0, parsedA <= 1 else { return nil }
            a = parsedA
        }
        let h = ((hDeg.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360.0
        let s = sPct / 100.0
        let l = lPct / 100.0

        if s == 0 {
            return ColorValue(red: l, green: l, blue: l, alpha: a)
        }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue2rgb(_ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6 }
            return p
        }
        return ColorValue(
            red: hue2rgb(h + 1.0 / 3.0),
            green: hue2rgb(h),
            blue: hue2rgb(h - 1.0 / 3.0),
            alpha: a
        )
    }
}

public struct ClassificationResult: Equatable, Sendable {
    public let kind: ClipKind
    public let title: String
    public let subtitle: String
    public let urlHost: String?
    public let codeLanguage: String?
    public let colorHex: String?
}

public enum ContentClassifier {
    public static func classify(text: String) -> ClassificationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Color detection
        if let color = ColorParser.parse(trimmed) {
            return ClassificationResult(
                kind: .color,
                title: color.hexString,
                subtitle: color.rgbString,
                urlHost: nil,
                codeLanguage: nil,
                colorHex: color.hexString
            )
        }

        // 2. Link detection
        if !trimmed.contains("\n"), !trimmed.contains(" "),
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = url.host, !host.isEmpty {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let pathTitle = url.path.isEmpty || url.path == "/" ? cleanHost : url.path
            return ClassificationResult(
                kind: .link,
                title: cleanHost,
                subtitle: pathTitle,
                urlHost: cleanHost,
                codeLanguage: nil,
                colorHex: nil
            )
        }

        // 3. JSON detection
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
            (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            let firstLine = firstNonEmptyLine(trimmed)
            return ClassificationResult(
                kind: .code,
                title: firstLine,
                subtitle: "JSON",
                urlHost: nil,
                codeLanguage: "JSON",
                colorHex: nil
            )
        }

        // 4. Programming language / code heuristics
        if let lang = detectCodeLanguage(trimmed) {
            let firstLine = firstNonEmptyLine(trimmed)
            return ClassificationResult(
                kind: .code,
                title: firstLine,
                subtitle: lang,
                urlHost: nil,
                codeLanguage: lang,
                colorHex: nil
            )
        }

        // 5. Plain text
        let firstLine = firstNonEmptyLine(trimmed)
        return ClassificationResult(
            kind: .text,
            title: firstLine,
            subtitle: "",
            urlHost: nil,
            codeLanguage: nil,
            colorHex: nil
        )
    }

    public static func detectCodeLanguage(_ text: String) -> String? {
        guard text.count >= 12 else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        if text.hasPrefix("#!/") || text.hasPrefix("curl ") || text.hasPrefix("git ") || text.hasPrefix("docker ") || text.hasPrefix("swift ") {
            return "Shell"
        }

        var scores: [String: Int] = [:]
        func bump(_ lang: String, _ points: Int = 2) {
            scores[lang, default: 0] += points
        }

        if text.contains("func ") && (text.contains("->") || text.contains("{")) { bump("Swift", 3) }
        if text.contains("import Foundation") || text.contains("import AppKit") || text.contains("import SwiftUI") { bump("Swift", 4) }
        if text.contains("guard let ") || (text.contains("struct ") && text.contains(": ")) { bump("Swift", 3) }

        if text.contains("const ") || text.contains("export ") || text.contains("interface ") { bump("TypeScript", 2) }
        if text.contains("=>") || text.contains("async function") || text.contains("console.log") { bump("TypeScript", 2) }
        if text.contains(": string") || text.contains(": number") || text.contains("Promise<") { bump("TypeScript", 3) }

        if text.contains("def ") && text.contains(":") { bump("Python", 3) }
        if text.contains("import ") && (text.contains("from ") || text.contains("print(")) { bump("Python", 2) }
        if text.contains("if __name__ ==") || text.contains("elif ") { bump("Python", 4) }

        if text.contains("fn ") && (text.contains("->") || text.contains("let mut ")) { bump("Rust", 3) }
        if text.contains("impl ") || text.contains("pub struct ") || text.contains("println!(") { bump("Rust", 3) }

        if text.contains("package ") && text.contains("func ") { bump("Go", 4) }
        if text.contains(":= ") || text.contains("fmt.Print") { bump("Go", 2) }

        let upper = text.uppercased()
        if (upper.contains("SELECT ") && upper.contains(" FROM ")) ||
            upper.contains("CREATE TABLE ") ||
            (upper.contains("INSERT INTO ") && upper.contains("VALUES")) {
            bump("SQL", 4)
        }

        if text.contains("<div") || text.contains("<html") || (text.contains("</") && text.contains(">") && text.contains("<")) {
            bump("HTML", 3)
        }

        if text.contains("{") && text.contains("}") && (text.contains("display:") || text.contains("background:") || text.contains("color:")) {
            bump("CSS", 3)
        }

        if let best = scores.max(by: { $0.value < $1.value }), best.value >= 3 {
            return best.key
        }

        if lines.count >= 2 {
            let codeSymbols = ["{", "}", "=>", "->", "::", ");", "=="]
            let hits = codeSymbols.filter { text.contains($0) }.count
            if hits >= 3 {
                return "Code"
            }
        }

        return nil
    }

    private static func firstNonEmptyLine(_ text: String) -> String {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                return String(t.prefix(80))
            }
        }
        return String(text.prefix(80))
    }
}

public enum CodeTokenKind: Sendable {
    case plain
    case keyword
    case string
    case comment
    case number
    case type
}

public struct CodeToken: Equatable, Sendable {
    public let text: String
    public let kind: CodeTokenKind
}

public enum CodeHighlighter {
    private static let keywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "import", "return", "guard", "if", "else",
        "for", "while", "switch", "case", "public", "private", "internal", "async", "await", "try", "catch", "throw",
        "const", "function", "export", "default", "interface", "type", "from", "new", "true", "false", "null", "nil",
        "def", "lambda", "with", "as", "yield", "elif", "None", "True", "False",
        "fn", "pub", "mut", "impl", "match", "use", "mod",
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "DELETE", "CREATE", "TABLE", "JOIN", "ORDER", "BY"
    ]

    public static func tokenize(_ source: String) -> [CodeToken] {
        var tokens: [CodeToken] = []
        let chars = Array(source)
        let n = chars.count
        var i = 0

        while i < n {
            let c = chars[i]

            if (c == "/" && i + 1 < n && chars[i + 1] == "/") ||
                (c == "#" && (i == 0 || chars[i - 1] == "\n" || chars[i - 1] == " ")) {
                let start = i
                while i < n && chars[i] != "\n" { i += 1 }
                tokens.append(CodeToken(text: String(chars[start..<i]), kind: .comment))
                continue
            }

            if c == "\"" || c == "'" {
                let quote = c
                let start = i
                i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == quote {
                        i += 1
                        break
                    }
                    if chars[i] == "\n" { break }
                    i += 1
                }
                tokens.append(CodeToken(text: String(chars[start..<i]), kind: .string))
                continue
            }

            if c.isNumber {
                let start = i
                while i < n && (chars[i].isNumber || chars[i] == "." || chars[i] == "x" || chars[i].isHexDigit) {
                    i += 1
                }
                tokens.append(CodeToken(text: String(chars[start..<i]), kind: .number))
                continue
            }

            if c.isLetter || c == "_" {
                let start = i
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                let word = String(chars[start..<i])
                if keywords.contains(word) {
                    tokens.append(CodeToken(text: word, kind: .keyword))
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    tokens.append(CodeToken(text: word, kind: .type))
                } else {
                    tokens.append(CodeToken(text: word, kind: .plain))
                }
                continue
            }

            let start = i
            i += 1
            while i < n {
                let ch = chars[i]
                if ch.isLetter || ch.isNumber || ch == "_" || ch == "\"" || ch == "'" || ch == "/" || ch == "#" {
                    break
                }
                i += 1
            }
            tokens.append(CodeToken(text: String(chars[start..<i]), kind: .plain))
        }

        return tokens
    }
}
