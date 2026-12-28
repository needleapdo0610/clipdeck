import AppKit
import CoreText

public struct CodeShotNoteRun: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case text, reference, tag }
    public let kind: Kind
    public let text: String
    public init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }
}

public enum CodeShotNoteBlock: Equatable, Sendable {
    case heading(title: String, date: String?)
    case bullet(level: Int, marker: String, runs: [CodeShotNoteRun])
    case paragraph(runs: [CodeShotNoteRun])
    case blank
}

/// Structured notes such as a standup report, typeset as a document instead of code.
public enum CodeShotNotes {
    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let bulletPattern = regex(#"^(\s*)([-*+\u2022]|\d{1,3}[.)])\s+(.*)$"#)
    private static let headingDate = #"\s*(?:[(（]([^)）]+)[)）])?\s*$"#
    private static let bracketHeading = regex(#"^\[([^\[\]]+)\]"# + headingDate)
    private static let markdownHeading = regex(#"^#{1,6}\s+(.+?)"# + headingDate)
    private static let boldHeading = regex(#"^\*\*(.+?)\*\*"# + headingDate)

    private static func groups(_ regex: NSRegularExpression, _ line: String) -> [String?]? {
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: line).map { String(line[$0]) } }
    }
    static func bullet(_ line: String) -> (indent: Int, marker: String, text: String)? {
        guard let parts = groups(bulletPattern, line) else { return nil }
        return ((parts[0] ?? "").count, parts[1] ?? "-", parts[2] ?? "")
    }
    static func heading(_ line: String) -> (title: String, date: String?)? {
        for regex in [bracketHeading, markdownHeading, boldHeading] {
            if let parts = groups(regex, line), let title = parts[0] { return (title.trimmingCharacters(in: .whitespaces), parts[1]) }
        }
        return nil
    }

    public static func isNotes(_ text: String) -> Bool {
        var bullets = 0, headings = 0, markdownHeadings = 0, markers = Set<String>()
        for line in CodeShotLayout.tidy(text) {
            if let item = bullet(line) { bullets += 1; if item.indent == 0 { markers.insert(item.marker) } }
            else if heading(line) != nil { headings += 1; if line.hasPrefix("#") { markdownHeadings += 1 } }
        }
        // `-` and `+` side by side is a diff, and `#` lines alone are more likely script comments than headings.
        if markers.isSuperset(of: ["-", "+"]) { return false }
        let structured = bullets >= 2 || (bullets >= 1 && headings >= 1) || headings - markdownHeadings >= 2
        return structured && !CodeLanguage.hasCodeStructure(text)
    }

    public static func parse(_ text: String) -> [CodeShotNoteBlock] {
        var blocks: [CodeShotNoteBlock] = [], indents: [Int] = []
        for line in CodeShotLayout.tidy(text) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.blank); continue }
            if let item = bullet(line) {
                let indent = item.indent < 2 ? 0 : item.indent
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                let marker = item.marker.first?.isNumber == true ? item.marker : (indents.count == 1 ? "•" : "◦")
                blocks.append(.bullet(level: min(indents.count, 3), marker: marker, runs: runs(item.text)))
                continue
            }
            indents = []
            if let section = heading(line) { blocks.append(.heading(title: section.title, date: section.date)) }
            else { blocks.append(.paragraph(runs: runs(line.trimmingCharacters(in: .whitespaces)))) }
        }
        return blocks
    }

    /// Continuations of a chained reference: `~N`, `～N`, `、N`, `、#N` and `, #N`.
    private static let referenceChain = #"(?:\s*[~～]\s*#?\d+|\s*、\s*#?\d+|\s*[,，]\s*#\d+)*"#

    /// Splits a line into plain text, ticket or PR references, and `[Area]` tags.
    public static func runs(_ text: String) -> [CodeShotNoteRun] {
        let pattern = #"\[([^\[\]]+)\]|\b[A-Z][A-Z0-9]*-\d+"# + referenceChain + #"\b|\b[A-Za-z][\w.-]*#\d+"# + referenceChain + #"\b|(?<![\w#])#\d+"# + referenceChain + #"\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [CodeShotNoteRun(.text, text)] }
        let ns = text as NSString
        var result: [CodeShotNoteRun] = [], cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor { result.append(CodeShotNoteRun(.text, ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))) }
            if match.range(at: 1).location != NSNotFound { result.append(CodeShotNoteRun(.tag, ns.substring(with: match.range(at: 1)))) }
            else { result.append(CodeShotNoteRun(.reference, ns.substring(with: match.range))) }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length { result.append(CodeShotNoteRun(.text, ns.substring(from: cursor))) }
        return result
    }

    // MARK: Rendering

    private static let inset: CGFloat = 36, top: CGFloat = 30, bottom: CGFloat = 32
    private static let bodyLine: CGFloat = 25, headingLine: CGFloat = 28, levelIndent: CGFloat = 22
    private static let chipKey = NSAttributedString.Key("CodeShotChip")

    private final class ChipMetrics {
        let width: CGFloat, ascent: CGFloat, descent: CGFloat
        init(width: CGFloat, ascent: CGFloat, descent: CGFloat) { self.width = width; self.ascent = ascent; self.descent = descent }
    }
    private struct Palette {
        let text, heading, accent, muted, chipFill, chipText, hairline: CGColor
        init(_ theme: CodeTheme) {
            let index = CodeTheme.allCases.firstIndex(of: theme)!
            text = theme.token(.plain); muted = theme.muted
            heading = theme.color([0xF3F4F8, 0xECEFF4, 0x1F2328, 0x2F2A24][index])
            accent = theme.color([0x8AB4F8, 0x88C0D0, 0x0A69DA, 0x2E6F86][index])
            chipText = theme.color([0xB3B7C3, 0xB8C2D2, 0x57606A, 0x74685A][index])
            chipFill = theme.color([0x858895, 0x95A2B6, 0x6E7781, 0x897D70][index], alpha: theme.isDark ? 0.18 : 0.13)
            hairline = theme.isDark ? CGColor(gray: 1, alpha: 0.09) : CGColor(gray: 0, alpha: 0.09)
        }
    }
    private struct Fonts {
        let body = CodeShotFonts.text(16), heading = CodeShotFonts.text(18, weight: .semibold), date = CodeShotFonts.text(14)
        let reference = CodeShotFonts.mono(14.5, weight: .medium), chip = CodeShotFonts.text(12.5, weight: .medium)
    }

    private static func attributed(_ runs: [CodeShotNoteRun], fonts: Fonts, palette: Palette) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String), colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        for run in runs {
            switch run.kind {
            case .text: result.append(NSAttributedString(string: CodeShotLayout.spaced(run.text), attributes: [fontKey: fonts.body, colorKey: palette.text]))
            case .reference: result.append(NSAttributedString(string: run.text, attributes: [fontKey: fonts.reference, colorKey: palette.accent]))
            case .tag:
                // A tag is one unbreakable placeholder glyph; the chip itself is drawn after layout.
                let metrics = ChipMetrics(width: CodeShotFonts.width(run.text, font: fonts.chip) + 14, ascent: CTFontGetAscent(fonts.body), descent: CTFontGetDescent(fonts.body))
                var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1,
                    dealloc: { Unmanaged<ChipMetrics>.fromOpaque($0).release() },
                    getAscent: { Unmanaged<ChipMetrics>.fromOpaque($0).takeUnretainedValue().ascent },
                    getDescent: { Unmanaged<ChipMetrics>.fromOpaque($0).takeUnretainedValue().descent },
                    getWidth: { Unmanaged<ChipMetrics>.fromOpaque($0).takeUnretainedValue().width })
                guard let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(metrics).toOpaque()) else { continue }
                result.append(NSAttributedString(string: "\u{FFFC}", attributes: [fontKey: fonts.body, NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate, chipKey: run.text]))
            }
        }
        return result
    }
    private static func wrap(_ string: NSAttributedString, width: CGFloat) -> [CTLine] {
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var lines: [CTLine] = [], start = 0
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
    }
    private static func lineWidth(_ string: NSAttributedString) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil))
    }

    private enum Item { case line(CTLine, x: CGFloat, baseline: CGFloat), marker(String, x: CGFloat, baseline: CGFloat), hairline(y: CGFloat) }

    static func render(_ text: String, theme: CodeTheme, options: CodeShotOptions) -> CGImage? {
        let fonts = Fonts(), palette = Palette(theme)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String), colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let markerWidth: CGFloat = 18
        struct Laid { let string: NSAttributedString; let indent: CGFloat; let marker: String?; let block: CodeShotNoteBlock }
        let laid: [Laid] = parse(text).map { block in
            switch block {
            case .heading(let title, let date):
                let string = NSMutableAttributedString(string: CodeShotLayout.spaced(title), attributes: [fontKey: fonts.heading, colorKey: palette.heading])
                if let date { string.append(NSAttributedString(string: "\u{2003}" + date, attributes: [fontKey: fonts.date, colorKey: palette.muted])) }
                return Laid(string: string, indent: 0, marker: nil, block: block)
            case .bullet(let level, let marker, let runs):
                let base = CGFloat(level - 1) * levelIndent
                let gutter = max(markerWidth, CodeShotFonts.width(marker, font: fonts.body) + 6)
                return Laid(string: attributed(runs, fonts: fonts, palette: palette), indent: base + gutter, marker: marker, block: block)
            case .paragraph(let runs): return Laid(string: attributed(runs, fonts: fonts, palette: palette), indent: 0, marker: nil, block: block)
            case .blank: return Laid(string: NSAttributedString(), indent: 0, marker: nil, block: block)
            }
        }
        let natural = laid.map { $0.indent + lineWidth($0.string) }.max() ?? 0
        let cardWidth = ceil(min(720, max(360, natural + 2 * inset + 2)))
        let measure = cardWidth - 2 * inset

        func baseline(_ font: CTFont, in height: CGFloat) -> CGFloat {
            let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
            return (height - ascent - descent) / 2 + ascent
        }
        var items: [Item] = [], cursor = top, previous: CodeShotNoteBlock?, blankPending = false, inSection = false
        for entry in laid {
            switch entry.block {
            case .blank:
                blankPending = previous != nil
                continue
            case .heading:
                if previous != nil {
                    if inSection { items.append(.hairline(y: cursor + 15)) }
                    cursor += inSection ? 30 : 20
                }
                inSection = true
                for line in wrap(entry.string, width: measure) {
                    items.append(.line(line, x: 0, baseline: cursor + baseline(fonts.heading, in: headingLine)))
                    cursor += headingLine
                }
                cursor += 8
            case .bullet(let level, _, _):
                // Items breathe more than the lines inside an item; nested items hug their parent.
                if case .bullet(let previousLevel, _, _)? = previous { cursor += level > previousLevel ? 2 : level > 1 ? 4 : 8 }
                else if case .paragraph? = previous { cursor += 8 }
                if blankPending, case .bullet? = previous { cursor += 6 }
                let first = cursor + baseline(fonts.body, in: bodyLine)
                if let marker = entry.marker { items.append(.marker(marker, x: CGFloat(level - 1) * levelIndent, baseline: first)) }
                for line in wrap(entry.string, width: measure - entry.indent) {
                    items.append(.line(line, x: entry.indent, baseline: cursor + baseline(fonts.body, in: bodyLine)))
                    cursor += bodyLine
                }
            case .paragraph:
                if case .heading? = previous {} else if previous != nil { cursor += blankPending ? 12 : 6 }
                for line in wrap(entry.string, width: measure) {
                    items.append(.line(line, x: 0, baseline: cursor + baseline(fonts.body, in: bodyLine)))
                    cursor += bodyLine
                }
            }
            previous = entry.block; blankPending = false
        }
        if case .heading? = previous { cursor -= 8 }
        let body = CGSize(width: cardWidth, height: ceil(max(cursor, top + bodyLine) + bottom))

        return CodeShotRenderer.drawCard(body: body, theme: theme, options: options) { ctx, rect in
            let left = rect.minX + inset
            func y(_ fromTop: CGFloat) -> CGFloat { rect.maxY - fromTop }
            for item in items {
                switch item {
                case .hairline(let offset):
                    ctx.setFillColor(palette.hairline)
                    ctx.fill(CGRect(x: left, y: y(offset), width: measure, height: 1))
                case .marker(let marker, let x, let base):
                    let markerFont = marker.first?.isNumber == true ? fonts.body : CodeShotFonts.text(marker == "•" ? 16 : 14)
                    ctx.textPosition = CGPoint(x: left + x + (marker.first?.isNumber == true ? 0 : 3), y: y(base))
                    CTLineDraw(CodeShotFonts.line(marker, font: markerFont, color: palette.muted), ctx)
                case .line(let line, let x, let base):
                    let origin = CGPoint(x: left + x, y: y(base))
                    drawChips(in: line, origin: origin, fonts: fonts, palette: palette, ctx: ctx)
                    ctx.textPosition = origin; CTLineDraw(line, ctx)
                }
            }
        }
    }

    private static func drawChips(in line: CTLine, origin: CGPoint, fonts: Fonts, palette: Palette, ctx: CGContext) {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let label = attributes[chipKey.rawValue] as? String else { continue }
            let start = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            let center = origin.y + CTFontGetCapHeight(fonts.body) / 2
            let chip = CGRect(x: origin.x + start + 1, y: center - 10, width: width - 2, height: 20)
            ctx.setFillColor(palette.chipFill)
            ctx.addPath(CGPath(roundedRect: chip, cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.fillPath()
            ctx.textPosition = CGPoint(x: chip.minX + 6, y: center - CTFontGetCapHeight(fonts.chip) / 2)
            CTLineDraw(CodeShotFonts.line(label, font: fonts.chip, color: palette.chipText), ctx)
        }
    }
}
