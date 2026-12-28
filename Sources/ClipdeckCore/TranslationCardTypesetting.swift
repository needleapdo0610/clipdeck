import AppKit

/// Typesets translated text for the card with the same notes styling as Code Shot:
/// real bullets with hanging indents, monospace accent for IDs and PR references, muted [tags].
/// Pending lines (not yet translated) are shown muted.
public enum TranslationCardTypesetting {
    public struct Style {
        public var text: NSColor
        public var muted: NSColor
        public var accent: NSColor
        public var tag: NSColor
        public var bodySize: CGFloat
        public init(text: NSColor, muted: NSColor, accent: NSColor, tag: NSColor, bodySize: CGFloat = 13) {
            self.text = text; self.muted = muted; self.accent = accent; self.tag = tag; self.bodySize = bodySize
        }
    }

    static let bulletColumn: CGFloat = 14
    static let levelStep: CGFloat = 18

    /// Leading whitespace width of a line, in spaces (tabs count as 4).
    static func indentWidth(_ prefix: String) -> Int {
        var n = 0
        for c in prefix { if c == "\t" { n += 4 } else if c == " " || c == "\u{3000}" { n += 1 } }
        return n
    }

    static func isBullet(_ prefix: String) -> Bool {
        let t = prefix.trimmingCharacters(in: .whitespaces)
        guard let f = t.first else { return false }
        if ["-", "*", "+", "•", "‣", "◦", "·"].contains(f) { return t.count == 1 }
        return false
    }

    static func numberMarker(_ prefix: String) -> String? {
        let t = prefix.trimmingCharacters(in: .whitespaces)
        guard let f = t.first, f.isNumber else { return nil }
        return t
    }

    public static func attributed(lines: [TranslationLine], bodies: [String], pending: [Bool]? = nil, style: Style) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: style.bodySize)
        let mono = NSFont.monospacedSystemFont(ofSize: style.bodySize - 1, weight: .medium)
        // Nesting levels from indentation widths of bullet lines.
        var widths: [Int] = []
        for (i, line) in lines.enumerated() where isBullet(line.prefix) || numberMarker(line.prefix) != nil {
            let w = indentWidth(line.prefix)
            if !widths.contains(w) { widths.append(w) }
            _ = i
        }
        widths.sort()

        for (i, line) in lines.enumerated() {
            let isPending = pending?[i] ?? false
            let baseColor = isPending ? style.muted : style.text
            let text = i < bodies.count ? bodies[i] : line.body
            let bullet = isBullet(line.prefix)
            let number = numberMarker(line.prefix)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.hyphenationFactor = 0
            paragraph.paragraphSpacing = 2

            var lead = ""
            if bullet || number != nil {
                let level = widths.firstIndex(of: indentWidth(line.prefix)) ?? 0
                let left = CGFloat(level) * levelStep
                paragraph.firstLineHeadIndent = left
                paragraph.headIndent = left + bulletColumn + (number.map { CGFloat($0.count) * 5 } ?? 0)
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: paragraph.headIndent)]
                lead = (number ?? (level == 0 ? "•" : "◦")) + "\t"
            } else {
                let left = CGFloat(indentWidth(line.prefix)) * 4
                paragraph.firstLineHeadIndent = left
                paragraph.headIndent = left
            }

            let start = out.length
            if !lead.isEmpty {
                out.append(NSAttributedString(string: lead, attributes: [.font: body, .foregroundColor: isPending ? style.muted : style.muted]))
            }
            if line.translatable || !text.isEmpty {
                for run in CodeShotNotes.runs(text) {
                    var attrs: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: baseColor]
                    switch run.kind {
                    case .text: break
                    case .reference:
                        attrs[.font] = mono
                        attrs[.foregroundColor] = isPending ? style.muted : style.accent
                    case .tag:
                        attrs[.foregroundColor] = style.tag
                    }
                    let shown = run.kind == .tag ? "[" + run.text + "]" : run.text
                    out.append(NSAttributedString(string: shown, attributes: attrs))
                }
            } else if !bullet && number == nil {
                // Non-translatable plain line such as a code line: keep verbatim.
                out.append(NSAttributedString(string: line.prefix.trimmingCharacters(in: .newlines), attributes: [.font: mono, .foregroundColor: baseColor]))
            }
            let heading = text.trimmingCharacters(in: .whitespaces).hasPrefix("[") && !bullet && number == nil
            if heading {
                out.addAttribute(.font, value: NSFont.systemFont(ofSize: style.bodySize + 1, weight: .semibold), range: NSRange(location: start, length: out.length - start))
                paragraph.paragraphSpacingBefore = i == 0 ? 0 : 8
            }
            out.append(NSAttributedString(string: line.ending.isEmpty && i == lines.count - 1 ? "" : "\n", attributes: [.font: body]))
            out.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: start, length: out.length - start))
        }
        return out
    }
}
