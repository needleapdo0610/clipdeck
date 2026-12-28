import AppKit
import CoreText

public enum CodeLanguage: String, CaseIterable, Sendable {
    case auto, swift, typescript, javascript, python, rust, go, json, shell, sql, html, css, notes, plain
    public var title: String {
        switch self {
        case .typescript: return "TypeScript"; case .javascript: return "JavaScript"; case .json: return "JSON"; case .sql: return "SQL"
        case .html: return "HTML"; case .css: return "CSS"; case .plain: return "Plain text"
        default: return rawValue.capitalized
        }
    }
    public var defaultFilename: String {
        let ext: String
        switch self {
        case .swift: ext = "swift"; case .typescript: ext = "ts"; case .javascript: ext = "js"
        case .python: ext = "py"; case .rust: ext = "rs"; case .go: ext = "go"
        case .json: ext = "json"; case .shell: ext = "sh"; case .sql: ext = "sql"
        case .html: ext = "html"; case .css: ext = "css"; case .auto, .notes, .plain: ext = "txt"
        }
        return "snippet.\(ext)"
    }
    public func filename(for code: String) -> String {
        let jsx = code.range(of: #"<[A-Za-z][\w.:-]*(?:\s[^<>]*|\s*/?)>"#, options: .regularExpression) != nil
        if jsx && self == .typescript { return "snippet.tsx" }
        if jsx && self == .javascript { return "snippet.jsx" }
        return defaultFilename
    }
    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    /// Prose ends sentences with punctuation; code lines rarely do.
    static func readsAsSentence(_ text: String) -> Bool {
        text.components(separatedBy: "\n").contains { line in
            let end = line.trimmingCharacters(in: .whitespaces)
            guard let last = end.last, ".?!,。？！，".contains(last) else { return false }
            return !(last == "." && end.dropLast().last?.isNumber == true)
        }
    }
    static func hasCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
    }
    /// Evidence that the text is source code rather than prose or notes.
    public static func hasCodeStructure(_ text: String) -> Bool {
        let patterns = [
            #"^#!"#, #"[{}]"#, #"(?m);\s*$"#, #"=>|:="#,
            #"</?[A-Za-z][^>]*>"#, #"<!DOCTYPE"#, #"(?m)^\$ "#,
            #"(?m)^\s*(func|def|fn|function|class|struct|enum|interface|protocol|impl|package|const|var|pub|use|mod|guard|echo|then|fi)\b"#,
            #"(?im)^\s*(SELECT|INSERT|UPDATE|DELETE)\b"#,
            #"(?is)\b(SELECT\b.*\bFROM|INSERT\s+INTO|UPDATE\b.*\bSET|DELETE\s+FROM)\b"#,
        ]
        if patterns.contains(where: { matches($0, text) }) { return true }
        // Words like let, if, type or import also start sentences, so they count only with code syntax on the same line.
        if matches(#"(?m)^\s*(let|type|import|from|export|return|if|for|while)\b[^\n]*[=(){};'"<>]"#, text) && !CodeLanguage.readsAsSentence(text) { return true }
        // Import lines on their own, such as "import Foundation" or "from os import path".
        if matches(#"(?m)^\s*import\s+[\w.]+\s*$"#, text) || matches(#"(?m)^\s*from\s+[\w.]+\s+import\s+"#, text) { return true }
        // A period followed by a word character is member access or a decimal, not the end of a sentence.
        return matches(#"\w\s*=\s*\S"#, text) && !hasCJK(text) && !matches(#"[,?!:;。，、？！：；]|\.(?!\w)"#, text)
    }

    public static func detect(_ code: String) -> CodeLanguage {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8), (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")), (try? JSONSerialization.jsonObject(with: data)) != nil { return .json }
        if CodeShotNotes.isNotes(trimmed) { return .notes }
        // A method call such as console.log('hello') is code, but the same shape appears inside sentences.
        let call = matches(#"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\("#, trimmed) && !hasCJK(trimmed) && !matches(#"[,?!;。，、？！；]|\.(?!\w)"#, trimmed)
        if !hasCodeStructure(trimmed) && !call { return .plain }
        // A bare annotation also matches prose such as "Example: USD", so it needs TS/JS syntax around it.
        let scriptSyntax = matches(#"\b(interface|const|let|var|function|import|export|class|enum)\b|\btype\s+\w+\s*=|=>|[{}]"#, code)
        let annotation = scriptSyntax ? ":\\s*(string|number|boolean|[A-Z]\\w*)\\b" : "(?!)"
        let rules: [(CodeLanguage, [(String, Int)])] = [
            (.shell, [("^#!.*(ba|z|fi)?sh", 12), ("(?m)^\\s*\\$ ", 8), ("\\b(echo|export|mkdir|fi|then)\\b", 2)]),
            (.python, [("^#!.*python", 12), ("(?m)^\\s*(async )?def ", 7), ("\\bself\\b", 4), ("(?m)^\\s*(from \\w+ import|import \\w+)", 2)]),
            (.rust, [("\\bfn\\s+\\w+", 7), ("\\blet mut\\b|\\bimpl\\b|\\buse .*::", 6)]),
            (.go, [("(?m)^package \\w+", 8), (":=", 5), ("\\bfunc\\s+\\w+", 3)]),
            (.swift, [("\\bfunc\\s+\\w+", 12), ("\\b(guard|throws)\\b|->", 6), ("\\b(var|let)\\b", 2), ("(?m)^\\s*(extension|protocol)\\s+\\w+|^\\s*struct\\s+\\w+[^{\\n]*\\{\\s*(var|let|func|init)\\b", 8), ("\\b(import SwiftUI|import Foundation|struct \\w+: View)\\b", 8)]),
            (.typescript, [("\\b(interface|type)\\s+\\w+", 7), (annotation, 5), ("\\bas const\\b", 3)]),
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
        if lang == .plain || lang == .notes { return [CodeShotToken(text: code, kind: .plain)] }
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
    func color(_ hex: UInt, alpha: CGFloat = 1) -> CGColor { CGColor(red: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: alpha) }
    var isDark: Bool { self == .midnight || self == .nord }
    public var background: CGColor { color([0x1C1E27, 0x292E39, 0xFFFFFF, 0xF8F1E4][Self.allCases.firstIndex(of: self)!]) }
    public var titleBar: CGColor { color([0x242630, 0x333B49, 0xF2F4F7, 0xEDE3D2][Self.allCases.firstIndex(of: self)!]) }
    public var muted: CGColor { color([0x858895, 0x95A2B6, 0x6E7781, 0x897D70][Self.allCases.firstIndex(of: self)!]) }
    public func token(_ kind: CodeShotTokenKind) -> CGColor {
        let dark = isDark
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

enum CodeShotFonts {
    /// The proportional system font, falling back to PingFang TC for Chinese.
    static func text(_ size: CGFloat, weight: NSFont.Weight = .regular) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        let fallback = weight.rawValue >= NSFont.Weight.semibold.rawValue ? "PingFangTC-Semibold" : weight.rawValue >= NSFont.Weight.medium.rawValue ? "PingFangTC-Medium" : "PingFangTC-Regular"
        let cascade = [CTFontDescriptorCreateWithNameAndSize(fallback as CFString, size)]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), [kCTFontCascadeListAttribute: cascade] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
    static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> CTFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight) as CTFont
    }
    static func line(_ text: String, font: CTFont, color: CGColor? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        if let color { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
    static func width(_ text: String, font: CTFont) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, font: font), nil, nil, nil))
    }
}

public enum CodeShotLayout {
    public static func tidy(_ text: String) -> [String] {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for separator in ["\r", "\u{2028}", "\u{2029}", "\u{0085}"] { normalized = normalized.replacingOccurrences(of: separator, with: "\n") }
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
    /// Full-width and CJK punctuation already carries its own side bearing, so it never gets auto-spacing.
    private static func cjkPunctuation(_ char: Character) -> Bool {
        let punctuation: Set<Unicode.GeneralCategory> = [
            .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
            .initialPunctuation, .finalPunctuation, .otherPunctuation,
        ]
        // The full-width tilde is a math symbol rather than punctuation.
        let symbols: Set<UInt32> = [0xFF5E]
        return char.unicodeScalars.allSatisfy { punctuation.contains($0.properties.generalCategory) || symbols.contains($0.value) }
    }
    private static func latin(_ char: Character) -> Bool { char.isASCII && (char.isLetter || char.isNumber) }
    /// Puts a thin space between adjacent CJK and Latin characters.
    static func spaced(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for char in text {
            if let previous, !cjkPunctuation(previous), !cjkPunctuation(char),
               (cjk(previous) && latin(char)) || (latin(previous) && cjk(char)) { result.append("\u{2009}") }
            result.append(char); previous = char
        }
        return result
    }
    public static func rows(_ text: String, language: CodeLanguage) -> [CodeShotRow] {
        let lines = tidy(text)
        if language == .plain {
            // Hard newlines are the author's; only a line that is too long is soft-wrapped.
            var result: [CodeShotRow] = []
            for (index, line) in lines.enumerated() {
                var remaining = Array(spaced(line)), first = true
                if remaining.isEmpty { result.append(CodeShotRow(text: "", lineNumber: index + 1)); continue }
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
                    let fragment = String(remaining.prefix(end))
                    let row = first ? fragment.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) : fragment.trimmingCharacters(in: .whitespaces)
                    result.append(CodeShotRow(text: row, lineNumber: first ? index + 1 : nil)); first = false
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
        if resolved == .notes { return CodeShotNotes.render(code, theme: theme, options: options) }
        let rows = CodeShotLayout.rows(code, language: resolved)
        let lines = rows.map(\.text)
        let prose = resolved == .plain
        let font = prose ? CodeShotFonts.text(16) : CodeShotFonts.mono(16)
        let digitWidth = CodeShotFonts.width(prose ? "0" : "M", font: font)
        let gutter: CGFloat = options.lineNumbers ? CGFloat(String(lines.count).count) * digitWidth + 24 : 0
        let measuredWidth = lines.map { CodeShotFonts.width($0, font: font) }.max() ?? 0
        let lineHeight: CGFloat = prose ? 26 : 25, firstBaseline: CGFloat = prose ? 40 : 36
        let body = CGSize(width: ceil(max(260, measuredWidth + 64 + gutter)), height: CGFloat(lines.count) * lineHeight + (prose ? 52 : 56))
        return drawCard(body: body, theme: theme, options: options) { ctx, rect in
            func draw(_ text: String, x: CGFloat, y: CGFloat, color: CGColor) {
                ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(CodeShotFonts.line(text, font: font, color: color), ctx)
            }
            let tokens = CodeTokenizer.tokenize(lines.joined(separator: "\n"), language: resolved)
            var row = 0, advance: CGFloat = 0
            for token in tokens {
                let fragments = token.text.components(separatedBy: "\n")
                for (i, fragment) in fragments.enumerated() {
                    if i > 0 { row += 1; advance = 0 }
                    let y = rect.maxY - firstBaseline - CGFloat(row) * lineHeight
                    if !fragment.isEmpty { draw(fragment, x: rect.minX + 32 + gutter + advance, y: y, color: theme.token(token.kind)); advance += CodeShotFonts.width(fragment, font: font) }
                }
            }
            if options.lineNumbers { for i in 0..<lines.count {
                guard let lineNumber = rows[i].lineNumber else { continue }
                let number = String(lineNumber), x = rect.minX + 32 + CGFloat(String(lines.count).count - number.count) * digitWidth
                draw(number, x: x, y: rect.maxY - firstBaseline - CGFloat(i) * lineHeight, color: theme.muted)
            } }
        }
    }

    /// Draws the backdrop, card and optional window frame, then calls `content` with the card area below the title bar.
    static func drawCard(body: CGSize, theme: CodeTheme, options: CodeShotOptions, content: (CGContext, CGRect) -> Void) -> CGImage? {
        let bar: CGFloat = options.windowFrame ? 40 : 0, pad = options.padding.amount
        let width = body.width, height = body.height + bar
        let total = CGSize(width: width + 2 * pad, height: height + 2 * pad)
        guard let ctx = CGContext(data: nil, width: Int(total.width * 2), height: Int(total.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        let rect = CGRect(x: pad, y: pad, width: width, height: height)
        let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        // The backdrop API samples its base only for Auto.
        if options.backdrop != .transparent, let base = ctx.makeImage() { CanvasBackdrop.draw(options.backdrop, base: base, canvas: CGRect(origin: .zero, size: total), solid: AnnotationColor(r: 0.18, g: 0.2, b: 0.25), pixelScale: 2, in: ctx) }
        if pad > 0 && options.backdrop != .transparent { CanvasCard.shadow(path: path, contentSize: rect.size, in: ctx) }
        ctx.saveGState(); ctx.addPath(path); ctx.clip(); ctx.setFillColor(theme.background); ctx.fill(rect)
        let contentRect = CGRect(x: rect.minX, y: rect.minY, width: width, height: height - bar)
        if options.windowFrame {
            CanvasCard.titleBar(content: contentRect, barHeight: bar, color: theme.titleBar, separator: nil, in: ctx)
            if let title = options.title, !title.isEmpty {
                let titleLine = CodeShotFonts.line(title, font: CodeShotFonts.text(12), color: theme.muted)
                let titleWidth = CGFloat(CTLineGetTypographicBounds(titleLine, nil, nil, nil))
                ctx.saveGState(); ctx.clip(to: CGRect(x: rect.minX + 85, y: rect.maxY - bar, width: max(0, width - 170), height: bar))
                ctx.textPosition = CGPoint(x: rect.midX - titleWidth / 2, y: rect.maxY - bar / 2 - 4); CTLineDraw(titleLine, ctx); ctx.restoreGState()
            }
        }
        content(ctx, contentRect)
        ctx.restoreGState()
        if options.backdrop == .rustStone {
            let scale: CGFloat = 2
            let card = CGRect(x: rect.minX * scale, y: (total.height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
            CanvasBackdrop.applyRustWindowLight(in: ctx, card: card, cardRadius: 12 * scale)
        }
        return ctx.makeImage()
    }
}
