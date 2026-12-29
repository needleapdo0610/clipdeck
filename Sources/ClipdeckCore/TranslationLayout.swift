import Foundation

/// One source line split so that only its natural-language body is translated.
public struct TranslationLine: Equatable, Sendable {
    /// Indentation plus list/quote/heading marker, kept verbatim.
    public var prefix: String
    public var body: String
    /// Trailing whitespace, kept verbatim.
    public var suffix: String
    /// Line ending that followed the line ("\n", "\r\n", "\r" or "").
    public var ending: String
    /// False for blank lines, code fences and fenced code.
    public var translatable: Bool
    /// UTF-16 offset of `body` in the original text, used to slice rich text.
    public var bodyOffset: Int
}

public struct MaskedText: Equatable, Sendable {
    public var text: String
    public var tokens: [String]
}

public enum TranslationLayout {
    public static let open = "\u{27E6}", close = "\u{27E7}"
    public static func placeholder(_ index: Int) -> String { "\(open)\(index)\(close)" }

    // MARK: Lines

    public static func split(_ text: String) -> [TranslationLine] {
        var lines: [TranslationLine] = []
        let ns = text as NSString
        var start = 0
        var inFence = false
        var i = 0
        while true {
            // Find the next line break.
            var end = i
            var endingLength = 0
            while end < ns.length {
                let c = ns.character(at: end)
                if c == 10 { endingLength = 1; break }
                if c == 13 { endingLength = (end + 1 < ns.length && ns.character(at: end + 1) == 10) ? 2 : 1; break }
                end += 1
            }
            let line = ns.substring(with: NSRange(location: start, length: end - start))
            let ending = ns.substring(with: NSRange(location: end, length: endingLength))
            lines.append(parse(line: line, ending: ending, offset: start, inFence: &inFence))
            if endingLength == 0 { break }
            i = end + endingLength
            start = i
            if start == ns.length {
                lines.append(parse(line: "", ending: "", offset: start, inFence: &inFence))
                break
            }
        }
        return lines
    }

    static func parse(line: String, ending: String, offset: Int, inFence: inout Bool) -> TranslationLine {
        let chars = Array(line)
        var i = 0
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\u{3000}" || c == "\u{00A0}" }
        while i < chars.count && isSpace(chars[i]) { i += 1 }
        let trimmed = String(chars[i...])
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            inFence.toggle()
            return TranslationLine(prefix: line, body: "", suffix: "", ending: ending, translatable: false, bodyOffset: offset + line.utf16.count)
        }
        if inFence || trimmed.isEmpty {
            return TranslationLine(prefix: line, body: "", suffix: "", ending: ending, translatable: false, bodyOffset: offset + line.utf16.count)
        }
        // Block quotes.
        while i < chars.count && chars[i] == ">" {
            i += 1
            if i < chars.count && chars[i] == " " { i += 1 }
        }
        // Headings.
        var j = i
        while j < chars.count && chars[j] == "#" { j += 1 }
        if j > i && j - i <= 6 && j < chars.count && chars[j] == " " { i = j + 1 }
        // List markers.
        if let markerEnd = listMarkerEnd(chars, from: i) { i = markerEnd }
        // Nested quotes/lists like "- > text" are rare; one pass is enough.
        var end = chars.count
        while end > i && isSpace(chars[end - 1]) { end -= 1 }
        let prefix = String(chars[0..<i])
        let body = String(chars[i..<end])
        let suffix = String(chars[end...])
        let bodyOffset = offset + prefix.utf16.count
        return TranslationLine(prefix: prefix, body: body, suffix: suffix, ending: ending, translatable: hasLetters(body), bodyOffset: bodyOffset)
    }

    /// Returns the index after a list marker and its following spaces, or nil.
    static func listMarkerEnd(_ chars: [Character], from start: Int) -> Int? {
        var i = start
        guard i < chars.count else { return nil }
        let bullets: Set<Character> = ["-", "*", "+", "•", "‣", "◦", "▪", "·", "–"]
        if bullets.contains(chars[i]) {
            i += 1
        } else if chars[i].isNumber || (chars[i] == "(" && i + 1 < chars.count && chars[i + 1].isNumber) {
            let paren = chars[i] == "("
            if paren { i += 1 }
            while i < chars.count && chars[i].isNumber { i += 1 }
            if paren {
                guard i < chars.count && chars[i] == ")" else { return nil }
                i += 1
            } else {
                guard i < chars.count && [".", ")", "、", "．"].contains(chars[i]) else { return nil }
                i += 1
            }
        } else if chars[i].isLetter && chars[i].isASCII && i + 1 < chars.count && [".", ")"].contains(chars[i + 1]) {
            i += 2
        } else {
            return nil
        }
        // A marker must be followed by whitespace (or end the line).
        let ideographic = i > 0 && (chars[i - 1] == "、" || chars[i - 1] == "．")
        guard ideographic || i == chars.count || chars[i] == " " || chars[i] == "\t" else { return nil }
        while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        // Task list checkbox.
        if i + 2 < chars.count && chars[i] == "[" && ["]", "x", "X", " "].contains(String(chars[i + 1])) && chars[i + 2] == "]" {
            i += 3
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }
        return i
    }

    static func hasLetters(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.letters.contains($0) } }

    // MARK: Masking

    /// Patterns that are never translated, in priority order.
    static let protectedPatterns: [String] = [
        #"`[^`\n]+`"#,                                                   // inline code
        #"(?:https?://|www\.)[^\s<>\u3000]+"#,                             // URLs
        #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,                  // e-mail
        #"(?<![A-Za-z0-9_/])(?:~|\.{1,2})?/?(?:[A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+"#, // paths (ASCII only, so "staging/preview/正式站" keeps its Chinese translatable)
        #"(?<![\w/])[A-Za-z0-9._-]+#\d+"#,                                  // repo#123
        #"(?<![\w&])#\d+"#,                                                 // #123
        #"\b\p{Lu}[\p{Lu}\p{N}]+-\d+\b"#,                                    // TICKET-123
        #"\b\d+(?:\.\d+){2,}\b|\bv\d+(?:\.\d+)+\b"#,                         // versions
        #"\b\d{4}[-/.]\d{1,2}[-/.]\d{1,2}\b|\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b"#, // dates
        #"\b[\w-]+\.(?:swift|ts|tsx|js|jsx|py|rb|go|rs|json|ya?ml|toml|md|txt|csv|xml|html|css|sh|sql|png|jpe?g|gif|pdf|zip|app|plist|lock)\b"#, // file names
        #"\b\w*[A-Za-z]\w*_\w+\b"#,                                        // snake_case identifiers
        #"\b\p{Ll}+\p{Lu}\w*\b"#,                                          // camelCase identifiers
    ]

    /// Ranges of runs still written in the source script after translation: Han when translating into a
    /// non-Chinese language, Latin words when translating into Chinese. Protected tokens are excluded.
    public static func leftoverSourceRuns(in text: String, target: String) -> [NSRange] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var protectedRanges = IndexSet()
        for p in protectedPatterns { regex(p).enumerateMatches(in: text, range: full) { m, _, _ in if let m { protectedRanges.insert(integersIn: m.range.location..<NSMaxRange(m.range)) } } }
        let toChinese = target.hasPrefix("zh")
        let pattern = toChinese ? #"[A-Za-z][A-Za-z'’-]*(?:[ ]+[A-Za-z][A-Za-z'’-]*)*"# : #"\p{Han}+"#
        if toChinese {
            for p in latinKeepPatterns { regex(p).enumerateMatches(in: text, range: full) { m, _, _ in if let m { protectedRanges.insert(integersIn: m.range.location..<NSMaxRange(m.range)) } } }
        }
        var out: [NSRange] = []
        regex(pattern).enumerateMatches(in: text, range: full) { m, _, _ in
            guard let m else { return }
            let r = m.range
            if protectedRanges.intersects(integersIn: r.location..<NSMaxRange(r)) { return }
            if toChinese {
                let w = ns.substring(with: r)
                // Short lowercase fragments and single letters are usually identifiers, not sentences.
                if w.count < 3 { return }
            }
            out.append(r)
        }
        return out
    }

    /// Replaces leftover runs, last first, with their translations.
    public static func replacing(_ text: String, runs: [NSRange], with replacements: [String]) -> String {
        let ns = NSMutableString(string: text)
        for (r, t) in zip(runs, replacements).reversed() { ns.replaceCharacters(in: r, with: t) }
        return ns as String
    }

    /// Latin words that stay in Latin script when translating into Chinese.
    static let latinKeepPatterns: [String] = [
        #"\b\p{Lu}{2,}\b"#,                                                 // acronyms
        #"\b\p{Lu}\p{Ll}*\p{Lu}\w*\b"#,                                     // PascalCase / mixed case names
    ]

    static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    /// Replaces protected tokens with ⟦n⟧ placeholders. `keepLatin` also protects Latin-script words and names.
    public static func mask(_ body: String, keepLatin: Bool, keepHan: Bool = false, keepLowercaseLatin: Bool = true) -> MaskedText {
        let ns = body as NSString
        let full = NSRange(location: 0, length: ns.length)
        var taken = IndexSet()
        var ranges: [NSRange] = []
        func take(_ r: NSRange) {
            guard r.length > 0, !taken.intersects(integersIn: r.location..<(r.location + r.length)) else { return }
            taken.insert(integersIn: r.location..<(r.location + r.length))
            ranges.append(r)
        }
        for p in protectedPatterns { regex(p).enumerateMatches(in: body, range: full) { m, _, _ in if let m { take(m.range) } } }
        if keepLatin {
            for p in latinKeepPatterns { regex(p).enumerateMatches(in: body, range: full) { m, _, _ in if let m { take(m.range) } } }
            maskLatinWords(ns, taken: &taken, ranges: &ranges, includeLowercase: keepLowercaseLatin)
        }
        if keepLatin { ranges = mergeLatinRuns(ranges, in: ns) }
        if keepHan {
            // Chinese already in text bound for Chinese stays as written.
            regex(#"\p{Han}+"#).enumerateMatches(in: body, range: full) { m, _, _ in if let m { take(m.range) } }
        }
        ranges.sort { $0.location < $1.location }
        var out = ""
        var cursor = 0
        var tokens: [String] = []
        for r in ranges {
            out += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
            out += placeholder(tokens.count)
            tokens.append(ns.substring(with: r))
            cursor = r.location + r.length
        }
        out += ns.substring(from: cursor)
        return MaskedText(text: out, tokens: tokens)
    }

    /// Protects Latin words, but leaves an English sentence translatable: a capitalized word that
    /// starts a sentence and is followed by a lowercase word is treated as ordinary English.
    static func maskLatinWords(_ ns: NSString, taken: inout IndexSet, ranges: inout [NSRange], includeLowercase: Bool = true) {
        let word = regex(#"[A-Za-z][A-Za-z'’-]*"#)
        let full = NSRange(location: 0, length: ns.length)
        let matches = word.matches(in: ns as String, range: full).map { $0.range }.filter { !taken.intersects(integersIn: $0.location..<($0.location + $0.length)) }
        for (k, r) in matches.enumerated() {
            let w = ns.substring(with: r)
            if !includeLowercase, let first = w.first, first.isLowercase, w.allSatisfy({ !$0.isUppercase }) { continue }
            let capitalized = w.first!.isUppercase && w.dropFirst().allSatisfy { !$0.isUppercase }
            if capitalized && startsSentence(ns, at: r.location) {
                let next = k + 1 < matches.count ? matches[k + 1] : nil
                if let next, onlySpaces(ns, from: r.location + r.length, to: next.location) {
                    let n = ns.substring(with: next)
                    if n.first!.isLowercase { continue }
                } else if next == nil {
                    // A lone capitalized word at a sentence start, e.g. "Done".
                    if ns.substring(to: r.location).trimmingCharacters(in: .whitespaces).isEmpty { continue }
                }
            }
            taken.insert(integersIn: r.location..<(r.location + r.length))
            ranges.append(r)
        }
    }

    /// Joins protected Latin tokens separated only by spaces or "/" into one placeholder, e.g. "Ready on STG".
    static func mergeLatinRuns(_ ranges: [NSRange], in ns: NSString) -> [NSRange] {
        let sorted = ranges.sorted { $0.location < $1.location }
        var merged: [NSRange] = []
        func isLatin(_ r: NSRange) -> Bool {
            ns.substring(with: r).unicodeScalars.allSatisfy { $0.value < 128 && (CharacterSet.alphanumerics.contains($0) || "_-.#' /".unicodeScalars.contains($0)) } && ns.substring(with: r).unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
        }
        for r in sorted {
            if let last = merged.last, isLatin(last), isLatin(r) {
                let gap = ns.substring(with: NSRange(location: NSMaxRange(last), length: r.location - NSMaxRange(last)))
                if !gap.isEmpty && gap.allSatisfy({ $0 == " " || $0 == "/" }) || gap.isEmpty {
                    merged[merged.count - 1] = NSRange(location: last.location, length: NSMaxRange(r) - last.location)
                    continue
                }
            }
            merged.append(r)
        }
        return merged
    }

    static func onlySpaces(_ ns: NSString, from: Int, to: Int) -> Bool {
        guard to >= from else { return false }
        return ns.substring(with: NSRange(location: from, length: to - from)).allSatisfy { $0 == " " }
    }

    static func startsSentence(_ ns: NSString, at location: Int) -> Bool {
        var i = location - 1
        while i >= 0 && ns.character(at: i) == 32 { i -= 1 }
        if i < 0 { return true }
        let c = ns.character(at: i)
        // . : ; ! ? 。 ： ； ！ ？ ( （ [ 【
        return [46, 58, 59, 33, 63, 0x3002, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 40, 0xFF08, 91, 0x3010].contains(Int(c))
    }

    static func isHan(_ u: Unicode.Scalar) -> Bool { (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) }
    static func isLatinLetter(_ u: Unicode.Scalar) -> Bool { (65...90).contains(u.value) || (97...122).contains(u.value) }

    /// True for a bracketed heading whose "A / B" sides are one in the source language and one in the target language.
    public static func isBilingualHeading(_ body: String, source: String, target: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return false }
        let inner = trimmed[trimmed.index(after: trimmed.startIndex)..<close]
        let parts = inner.components(separatedBy: " / ")
        guard parts.count == 2 else { return false }
        func side(_ p: String) -> String? {
            let han = p.unicodeScalars.contains(where: isHan), latin = p.unicodeScalars.contains(where: isLatinLetter)
            if han && !latin { return "zh" }
            if latin && !han { return "latin" }
            return nil
        }
        guard let a = side(parts[0]), let b = side(parts[1]), a != b else { return false }
        let s = source.hasPrefix("zh") ? "zh" : "latin", t = target.hasPrefix("zh") ? "zh" : "latin"
        guard s != t else { return false }
        guard source.hasPrefix("zh") || target.hasPrefix("zh") else { return false }
        return true
    }

    /// True when the masked text still contains words to translate.
    public static func needsTranslation(_ masked: String) -> Bool {
        var s = masked
        for i in 0..<200 { s = s.replacingOccurrences(of: placeholder(i), with: "") }
        return hasLetters(s)
    }

    // MARK: Reassembly

    /// Restores tokens if every placeholder survived exactly once; returns nil otherwise.
    public static func unmask(_ translated: String, tokens: [String]) -> String? {
        var out = translated
        for (i, token) in tokens.enumerated() {
            let p = placeholder(i)
            guard out.components(separatedBy: p).count == 2 else { return nil }
            out = out.replacingOccurrences(of: p, with: token)
        }
        // No stray placeholders.
        guard !out.contains(open), !out.contains(close) else { return nil }
        return out
    }

    /// Splits a masked string into text pieces around placeholders, for translating piece by piece.
    public static func pieces(of masked: String, tokenCount: Int) -> [String] {
        var parts = [masked]
        for i in 0..<tokenCount {
            parts = parts.flatMap { $0.components(separatedBy: placeholder(i)) }
        }
        return parts
    }

    /// Joins translated pieces back with the original tokens, in placeholder order.
    public static func join(pieces: [String], masked: String, tokens: [String]) -> String {
        // Walk the masked string, emitting pieces and tokens in the order placeholders appear.
        var result = ""
        var pieceIndex = 0
        var rest = Substring(masked)
        while let r = rest.range(of: open) {
            _ = r
            let before = rest[rest.startIndex..<r.lowerBound]
            _ = before
            guard let closeRange = rest[r.upperBound...].range(of: close), let index = Int(rest[r.upperBound..<closeRange.lowerBound]) else { break }
            result += pieceIndex < pieces.count ? pieces[pieceIndex] : ""
            pieceIndex += 1
            result += index < tokens.count ? tokens[index] : ""
            rest = rest[closeRange.upperBound...]
        }
        result += pieceIndex < pieces.count ? pieces[pieceIndex] : ""
        return result
    }

    /// Chinese "，", "、", "：" and "；" become ASCII punctuation with a following space in English output.
    public static func fixPunctuationSpacing(_ translated: String, source: String, target: String) -> String {
        guard target == "en", source != "en" else { return translated }
        let chars = Array(translated)
        var out = ""
        for (i, c) in chars.enumerated() {
            out.append(c)
            guard [",", ":", ";"].contains(c), i + 1 < chars.count else { continue }
            let next = chars[i + 1]
            let prev = i > 0 ? chars[i - 1] : " "
            if next.isLetter || (next.isNumber && c != ":" && !prev.isNumber) || next == "[" || next == "(" || next == "`" || next == "#" {
                if !(prev.isNumber && next.isNumber) { out.append(" ") }
            }
        }
        return out
    }

    public static func assemble(_ lines: [TranslationLine], bodies: [String]) -> String {
        guard lines.count == bodies.count else { return lines.map { $0.prefix + $0.body + $0.suffix + $0.ending }.joined() }
        return zip(lines, bodies).map { $0.prefix + $1 + $0.suffix + $0.ending }.joined()
    }

    /// Latin words in a string (2+ ASCII letters), used to verify embedded English words survive zh->en translation.
    public static func latinWords(in text: String) -> [String] {
        let ns = text as NSString
        let matches = regex(#"[A-Za-z][A-Za-z'’-]{1,}"#).matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.map { ns.substring(with: $0.range) }
    }

    /// True when every Latin word from source still appears in translated (case-insensitive).
    public static func preservedLatinWords(source: String, translated: String) -> Bool {
        let words = latinWords(in: source)
        guard !words.isEmpty else { return true }
        let lower = translated.lowercased()
        return words.allSatisfy { lower.contains($0.lowercased()) }
    }

    /// Heuristic guard for garbled or low-confidence engine output (empty, leaked placeholders,
    /// degenerate word repetition, or mostly untranslated source script).
    public static func isLowConfidence(source: String, translated: String, sourceLang: String, targetLang: String) -> Bool {
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.contains(open) || trimmed.contains(close) { return true }
        let words = trimmed.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count >= 4 {
            var run = 1
            for i in 1..<words.count {
                if words[i] == words[i - 1] {
                    run += 1
                    if run >= 4 {
                        let repeated = String(repeating: words[i] + " ", count: 3).trimmingCharacters(in: .whitespaces)
                        if !source.lowercased().contains(repeated) { return true }
                    }
                } else {
                    run = 1
                }
            }
        }
        if sourceLang.hasPrefix("zh") && !targetLang.hasPrefix("zh") {
            let scalars = trimmed.unicodeScalars
            let hanCount = scalars.filter(isHan).count
            let latinCount = scalars.filter(isLatinLetter).count
            if hanCount >= 2 && latinCount == 0 { return true }
        }
        return false
    }
}
