import AppKit
import CoreText

public enum CodeLanguage: String, CaseIterable, Sendable {
    case auto, swift, typescript, javascript, python, rust, go, json, shell, sql, html, css, plain
    public var title: String {
        switch self { case .typescript: return "TypeScript"; case .javascript: return "JavaScript"; case .json: return "JSON"; case .sql: return "SQL"; case .html: return "HTML"; case .css: return "CSS"; default: return rawValue.capitalized }
    }
    public var defaultFilename: String {
        let ext: String
        switch self {
        case .swift: ext = "swift"; case .typescript: ext = "ts"; case .javascript: ext = "js"
        case .python: ext = "py"; case .rust: ext = "rs"; case .go: ext = "go"
        case .json: ext = "json"; case .shell: ext = "sh"; case .sql: ext = "sql"
        case .html: ext = "html"; case .css: ext = "css"; case .auto, .plain: ext = "txt"
        }
        return "snippet.\(ext)"
    }
    public func filename(for code: String) -> String {
        let jsx = code.range(of: #"<[A-Za-z][\w.:-]*(?:\s[^<>]*|\s*/?)>"#, options: .regularExpression) != nil
        if jsx && self == .typescript { return "snippet.tsx" }
        if jsx && self == .javascript { return "snippet.jsx" }
        return defaultFilename
    }
    public static func detect(_ code: String) -> CodeLanguage {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8), (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")), (try? JSONSerialization.jsonObject(with: data)) != nil { return .json }
        let rules: [(CodeLanguage, [(String, Int)])] = [
            (.shell, [("^#!.*(ba|z|fi)?sh", 12), ("(?m)^\\s*\\$ ", 8), ("\\b(echo|export|mkdir|fi|then)\\b", 2)]),
            (.python, [("^#!.*python", 12), ("(?m)^\\s*(async )?def ", 7), ("\\bself\\b", 4), ("(?m)^\\s*(from \\w+ import|import \\w+)", 2)]),
            (.rust, [("\\bfn\\s+\\w+", 7), ("\\blet mut\\b|\\bimpl\\b|\\buse .*::", 6)]),
            (.go, [("(?m)^package \\w+", 8), (":=", 5), ("\\bfunc\\s+\\w+", 3)]),
            (.swift, [("\\bfunc\\s+\\w+", 12), ("\\b(guard|throws)\\b|->", 6), ("\\b(var|let)\\b", 2), ("\\b(import SwiftUI|import Foundation|struct \\w+: View)\\b", 8)]),
            (.typescript, [("\\b(interface|type)\\s+\\w+", 7), (":\\s*(string|number|boolean|[A-Z]\\w*)\\b", 5), ("\\bas const\\b", 3)]),
            (.html, [("</?[a-zA-Z][^>]*>", 6), ("<!DOCTYPE", 8)]),
            (.css, [("[.#][\\w-]+\\s*\\{", 6), ("[\\w-]+\\s*:\\s*[^;]+;", 2)]),
            (.sql, [("(?i)\\b(SELECT|INSERT|UPDATE|DELETE)\\b.*\\b(FROM|INTO|SET)\\b", 8)]),
            (.javascript, [("\\b(const|function|export|import)\\b", 2), ("=>", 3), ("\\b(require|console)\\b", 3)])]
        var best: CodeLanguage = .plain, score = 0
        for (language, patterns) in rules {
            let value = patterns.reduce(0) { sum, rule in sum + ((try? NSRegularExpression(pattern: rule.0).numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))) ?? 0) * rule.1 }
            if value > score { best = language; score = value }
        }
        // Markup embedded in a JavaScript module is JSX, not an HTML document.
        let hasModuleSyntax = code.range(of: #"\b(import|export|const|function)\b|=>"#, options: .regularExpression) != nil
        let isDocument = trimmed.hasPrefix("<")
        if best == .html && hasModuleSyntax && !isDocument { return .javascript }
        return best
    }
}

public enum CodeShotTokenKind: Sendable { case plain, keyword, string, comment, number, type, function, property, punctuation, tag }
public struct CodeShotToken: Sendable { public let text: String; public let kind: CodeShotTokenKind }
public enum CodeTokenizer {
    public static func tokenize(_ code: String, language: CodeLanguage) -> [CodeShotToken] {
        let lang = language == .auto ? CodeLanguage.detect(code) : language
        if lang == .plain { return [CodeShotToken(text: code, kind: .plain)] }
        let hash = [.python, .shell].contains(lang)
        let slash = [.swift, .typescript, .javascript, .rust, .go, .json, .css].contains(lang)
        var parts: [String] = []
        if lang == .python { parts.append("(?s:''' .*? '''|\\\"\\\"\\\" .*? \\\"\\\"\\\")".replacingOccurrences(of: " ", with: "")) }
        if slash { parts.append("(?s:/\\*.*?(?:\\*/|$))|//[^\\n]*") }
        if hash { parts.append("#[^\\n]*") }
        if lang == .sql { parts.append("--[^\\n]*|(?s:/\\*.*?(?:\\*/|$))") }
        if lang == .html { parts.append("(?s:<!--.*?(?:-->|$))|</?[A-Za-z][\\w:-]*") }
        parts += ["\\\"(?:\\\\.|[^\\\"\\\\])*\\\"|'(?:\\\\.|[^'\\\\])*'|`(?:\\\\.|[^`\\\\])*`", "\\b[0-9]+(?:\\.[0-9]+)?\\b", "[A-Za-z_$][A-Za-z0-9_$-]*", "[^\\w\\s]", "\\s+", "."]
        guard let regex = try? NSRegularExpression(pattern: parts.joined(separator: "|")) else { return [CodeShotToken(text: code, kind: .plain)] }
        let ns = code as NSString
        let keywords = Set("import from export default const let var return function class interface type public private static func guard else if for while in switch case struct enum protocol extension throws async await try self def lambda pass None True False fn mut impl pub use mod match package go defer map range select chan true false null undefined new this throw break continue as is nil where some any SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE JOIN AND OR NOT CREATE TABLE echo then fi do done".split(separator: " ").map(String.init))
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { match in
            let value = ns.substring(with: match.range), first = value.first
            let after = match.range.location + match.range.length
            var next = after
            while next < ns.length, let scalar = UnicodeScalar(ns.character(at: next)), CharacterSet.whitespacesAndNewlines.contains(scalar) { next += 1 }
            let nextCharacter = next < ns.length ? ns.substring(with: NSRange(location: next, length: 1)) : ""
            let kind: CodeShotTokenKind
            if value.hasPrefix("//") || value.hasPrefix("/*") || value.hasPrefix("#") || value.hasPrefix("--") || value.hasPrefix("<!--") { kind = .comment }
            else if first == "\"" || first == "'" || first == "`" { kind = lang == .json && nextCharacter == ":" ? .property : .string }
            else if lang == .html && value.hasPrefix("<") { kind = .tag }
            else if keywords.contains(value) || (lang == .sql && keywords.contains(value.uppercased())) { kind = .keyword }
            else if first?.isNumber == true { kind = .number }
            else if first?.isLetter == true || first == "_" || first == "$" {
                if lang == .python && ["int", "str", "list", "dict", "set", "tuple", "float", "bool", "bytes", "object"].contains(value) { kind = .type }
                else if nextCharacter == "(" { kind = .function }
                else if first?.isUppercase == true { kind = .type }
                else if nextCharacter == ":" || (lang == .html && nextCharacter == "=") { kind = .property }
                else { kind = .plain }
            } else if first?.isWhitespace == true { kind = .plain } else { kind = .punctuation }
            return CodeShotToken(text: value, kind: kind)
        }
    }
}

public enum CodeTheme: String, CaseIterable, Sendable {
    case midnight, nord, light, paper
    public var title: String { switch self { case .light: return "Daylight"; case .nord: return "Frost"; default: return rawValue.capitalized } }
    private func color(_ hex: UInt) -> CGColor { CGColor(red: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: 1) }
    public var background: CGColor { color([0x1C1E27, 0x292E39, 0xFFFFFF, 0xF8F1E4][Self.allCases.firstIndex(of: self)!]) }
    public var titleBar: CGColor { color([0x242630, 0x333B49, 0xF2F4F7, 0xEDE3D2][Self.allCases.firstIndex(of: self)!]) }
    public var muted: CGColor { color([0x858895, 0x95A2B6, 0x6E7781, 0x897D70][Self.allCases.firstIndex(of: self)!]) }
    public func token(_ kind: CodeShotTokenKind) -> CGColor {
        let dark = self == .midnight || self == .nord
        switch kind {
        case .keyword: return color(dark ? 0xF18BB5 : 0xA62660)
        case .string: return color(dark ? 0xEBA080 : 0xA13F27)
        case .comment: return muted
        case .number: return color(dark ? 0xD6B2FA : 0x7350A2)
        case .type, .tag: return color(dark ? 0x80D3DD : 0x006F83)
        case .function: return color(dark ? 0xA9C7F4 : 0x315EA8)
        case .property: return color(dark ? 0xDCCB91 : 0x8A5900)
        case .punctuation, .plain: return color(dark ? 0xD9DEE8 : 0x333943)
        }
    }
}

public enum CodePadding: String, CaseIterable, Sendable { case none, s, m, l
    public var amount: CGFloat { switch self { case .none: return 0; case .s: return 32; case .m: return 64; case .l: return 96 } }
    public var title: String { self == .none ? "None" : rawValue.uppercased() }
}
public struct CodeShotOptions {
    public var lineNumbers = false
    public var windowFrame = true
    public var title: String? = nil
    public var backdrop: CanvasFillStyle = .rustStone
    public var padding: CodePadding = .m
    public init() {}
}
public struct CodeShotRow {
    public let text: String
    public let lineNumber: Int?
}

public enum CodeShotLayout {
    public static func tidy(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n").map { line -> String in
            var result = "", column = 0
            for char in line {
                if char == "\t" { let count = 4 - column % 4; result += String(repeating: " ", count: count); column += count }
                else { result.append(char); column += 1 }
            }
            return result.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        let indent = lines.filter { !$0.isEmpty }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        lines = lines.map { $0.isEmpty ? "" : String($0.dropFirst(indent)) }
        while lines.first == "" { lines.removeFirst() }
        while lines.last == "" { lines.removeLast() }
        var result: [String] = [], blanks = 0
        for line in lines {
            blanks = line.isEmpty ? blanks + 1 : 0
            if blanks <= 2 { result.append(line) }
        }
        return result
    }

    private static func cjk(_ char: Character) -> Bool {
        char.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
    }
    public static func rows(_ text: String, language: CodeLanguage) -> [CodeShotRow] {
        let lines = tidy(text)
        if language == .plain {
            var paragraphs: [String] = [], paragraph = ""
            for line in lines + [""] {
                if line.isEmpty { if !paragraph.isEmpty { paragraphs.append(paragraph); paragraph = "" } }
                else { if !paragraph.isEmpty && !(paragraph.last.map(cjk) ?? false && line.first.map(cjk) ?? false) { paragraph += " " }; paragraph += line }
            }
            var result: [CodeShotRow] = []
            for (index, paragraph) in paragraphs.enumerated() {
                if index > 0 { result.append(CodeShotRow(text: "", lineNumber: nil)) }
                var chars: [Character] = []
                let source = Array(paragraph)
                for (i, char) in source.enumerated() {
                    if i > 0 {
                        let prev = source[i - 1]
                        let ascii: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }
                        if (cjk(prev) && ascii(char)) || (ascii(prev) && cjk(char)) { chars.append(" ") }
                    }
                    chars.append(char)
                }
                var remaining = chars
                var first = true
                while !remaining.isEmpty {
                    var width = 0, end = 0
                    while end < remaining.count {
                        let next = cjk(remaining[end]) ? 2 : 1
                        if width + next > 72 { break }; width += next; end += 1
                    }
                    if end == 0 { end = 1 }
                    if end < remaining.count {
                        while end < remaining.count && "、。，．！？）」』".contains(remaining[end]) { end += 1 }
                        while end > 1 && "「『（".contains(remaining[end - 1]) { end -= 1 }
                        if end < remaining.count && !cjk(remaining[end]) && !remaining[end].isWhitespace,
                           let space = remaining[..<end].lastIndex(where: { $0.isWhitespace }), space > 0 { end = space + 1 }
                    }
                    let line = String(remaining.prefix(end)).trimmingCharacters(in: .whitespaces)
                    result.append(CodeShotRow(text: line, lineNumber: first ? index + 1 : nil)); first = false
                    remaining.removeFirst(end)
                    while remaining.first?.isWhitespace == true { remaining.removeFirst() }
                }
            }
            return result.isEmpty ? [CodeShotRow(text: "", lineNumber: 1)] : result
        }
        // Short snippets can use a narrower measure; long snippets stay within 100 columns.
        let width = min(100, max(80, Int(sqrt(Double(max(1, lines.reduce(0) { $0 + $1.count })) * 3))))
        var result: [CodeShotRow] = []
        for (index, line) in lines.enumerated() {
            let indent = min(line.prefix { $0 == " " }.count + 4, width / 2)
            var remaining = line[...], first = true
            repeat {
                let prefix = first ? "" : String(repeating: " ", count: indent)
                let limit = width - prefix.count
                var count = min(limit, remaining.count)
                if count < remaining.count, let space = remaining.prefix(count).lastIndex(where: { $0.isWhitespace }), remaining.distance(from: remaining.startIndex, to: space) > limit / 2 { count = remaining.distance(from: remaining.startIndex, to: space) + 1 }
                let fragment = String(remaining.prefix(count)).trimmingCharacters(in: .init(charactersIn: " "))
                let original = first ? String(remaining.prefix(count)).replacingOccurrences(of: #" +$"#, with: "", options: .regularExpression) : fragment
                result.append(CodeShotRow(text: prefix + original, lineNumber: first ? index + 1 : nil))
                remaining = remaining.dropFirst(count)
                while remaining.first == " " { remaining = remaining.dropFirst() }
                first = false
            } while !remaining.isEmpty
        }
        return result.isEmpty ? [CodeShotRow(text: "", lineNumber: 1)] : result
    }
}

public enum CodeShotRenderer {
    public static func render(code: String, language: CodeLanguage = .auto, theme: CodeTheme = .midnight, options: CodeShotOptions = CodeShotOptions()) -> CGImage? {
        let resolved = language == .auto ? CodeLanguage.detect(code) : language
        let rows = CodeShotLayout.rows(code, language: resolved)
        let lines = rows.map(\.text)
        let font = resolved == .plain ? NSFont.systemFont(ofSize: 16) : NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        let ctFont = CTFontCreateWithName(font.fontName as CFString, 16, nil)
        let charWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: "M", attributes: [.font: font])), nil, nil, nil)
        let gutter: CGFloat = options.lineNumbers ? CGFloat(String(lines.count).count) * charWidth + 24 : 0
        let measuredWidth = lines.map { CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [.font: font])), nil, nil, nil) }.max() ?? 0
        let width = ceil(max(260, measuredWidth + 64 + gutter))
        let lineHeight: CGFloat = resolved == .plain ? 25 : 25, bar: CGFloat = options.windowFrame ? 40 : 0
        let height = CGFloat(lines.count) * lineHeight + 56 + bar, pad = options.padding.amount
        let total = CGSize(width: width + 2 * pad, height: height + 2 * pad)
        guard let ctx = CGContext(data: nil, width: Int(total.width * 2), height: Int(total.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        let rect = CGRect(x: pad, y: pad, width: width, height: height)
        let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        // The backdrop API samples its base only for Auto.
        if options.backdrop != .transparent, let base = ctx.makeImage() { CanvasBackdrop.draw(options.backdrop, base: base, canvas: CGRect(origin: .zero, size: total), solid: AnnotationColor(r: 0.18, g: 0.2, b: 0.25), pixelScale: 2, in: ctx) }
        if pad > 0 && options.backdrop != .transparent { CanvasCard.shadow(path: path, contentSize: rect.size, in: ctx) }
        ctx.saveGState(); ctx.addPath(path); ctx.clip(); ctx.setFillColor(theme.background); ctx.fill(rect)
        func draw(_ text: String, x: CGFloat, y: CGFloat, color: CGColor, font: CTFont) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
            ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, ctx)
        }
        if options.windowFrame {
            let content = CGRect(x: rect.minX, y: rect.minY, width: width, height: height - bar)
            CanvasCard.titleBar(content: content, barHeight: bar, color: theme.titleBar, separator: nil, in: ctx)
            let title = options.title ?? resolved.filename(for: code)
            let titleFont = CTFontCreateUIFontForLanguage(.system, 12, nil) ?? ctFont
            let titleLine = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): titleFont]))
            let titleWidth = CGFloat(CTLineGetTypographicBounds(titleLine, nil, nil, nil))
            ctx.saveGState(); ctx.clip(to: CGRect(x: rect.minX + 85, y: rect.maxY - bar, width: max(0, width - 170), height: bar))
            draw(title, x: rect.midX - titleWidth/2, y: rect.maxY - bar/2 - 4, color: theme.muted, font: titleFont); ctx.restoreGState()
        }
        let tokens = CodeTokenizer.tokenize(lines.joined(separator: "\n"), language: resolved)
        var row = 0, advance: CGFloat = 0
        for token in tokens {
            let fragments = token.text.components(separatedBy: "\n")
            for (i, fragment) in fragments.enumerated() {
                if i > 0 { row += 1; advance = 0 }
                let y = rect.maxY - bar - 36 - CGFloat(row) * lineHeight
                if !fragment.isEmpty { draw(fragment, x: rect.minX + 32 + gutter + advance, y: y, color: theme.token(token.kind), font: ctFont); advance += CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: fragment, attributes: [.font: font])), nil, nil, nil)) }
            }
        }
        if options.lineNumbers { for i in 0..<lines.count {
            guard let lineNumber = rows[i].lineNumber else { continue }
            let number = String(lineNumber), x = rect.minX + 32 + CGFloat(String(lines.count).count - number.count) * charWidth
            draw(number, x: x, y: rect.maxY - bar - 36 - CGFloat(i) * lineHeight, color: theme.muted, font: ctFont)
        } }
        ctx.restoreGState()
        if options.backdrop == .rustStone {
            let scale: CGFloat = 2
            let card = CGRect(x: rect.minX * scale, y: (total.height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
            CanvasBackdrop.applyRustWindowLight(in: ctx, card: card, cardRadius: 12 * scale)
        }
        return ctx.makeImage()
    }
}
