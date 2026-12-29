import Foundation

/// Translates a batch of plain strings from source to target, returning the same count in the same order.
/// Reports one finished segment: its index in the request and the translated text.
public typealias SegmentProgress = @Sendable (Int, String) -> Void

public protocol SegmentTranslator: Sendable {
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String]
    /// Translates and reports segments as they finish. Translators that answer in one piece just report at the end.
    func translate(_ segments: [String], from source: String, to target: String, progress: SegmentProgress?) async throws -> [String]
}

extension SegmentTranslator {
    public func translate(_ segments: [String], from source: String, to target: String, progress: SegmentProgress?) async throws -> [String] {
        let out = try await translate(segments, from: source, to: target)
        if let progress { for (i, s) in out.enumerated() { progress(i, s) } }
        return out
    }
}

/// Progress of a document translation, reported after each line is final.
public struct TranslationProgress: Sendable {
    /// Current text of every line body (translated, or the original while pending).
    public var bodies: [String]
    public var lines: [TranslationLine]
    /// True for lines whose translation is still pending.
    public var pending: [Bool]
    public var done: Int
    public var total: Int
    public var text: String { TranslationLayout.assemble(lines, bodies: bodies) }
}

public struct TranslationOutput: Sendable {
    public var text: String
    /// Translated body of each line (original body when the line was not translated).
    public var bodies: [String]
    public var lines: [TranslationLine]
    public var source: String
    public var target: String
}

public enum TranslationPipeline {
    /// Splits, masks, translates all bodies in one batch, validates placeholders and reassembles.
    public static func translate(_ text: String, settings: TranslationSettings, using translator: SegmentTranslator, direction: (source: String, target: String)? = nil, progress: (@Sendable (TranslationProgress) -> Void)? = nil) async throws -> TranslationOutput {
        let (source, target) = direction ?? TranslationDirection.resolve(text: text, languageA: settings.languageA, languageB: settings.languageB)
        let lines = TranslationLayout.split(text)
        // For zh -> en, pass ordinary embedded Latin words inline so NMT keeps natural grammar;
        // verify afterwards that every Latin word survived and fall back to masked translation if any was altered.
        let verifyInlineLatin = source.hasPrefix("zh") && target.hasPrefix("en")
        let keepLatin = source.hasPrefix("zh")
        var bodies = lines.map(\.body)
        var masks: [Int: MaskedText] = [:]
        var batch: [String] = []
        for (i, line) in lines.enumerated() where line.translatable {
            // "[Yesterday / 昨天完成事項]" already names the section in both languages; translating it would duplicate one side.
            if TranslationLayout.isBilingualHeading(line.body, source: source, target: target) { continue }
            let masked = TranslationLayout.mask(line.body, keepLatin: keepLatin, keepHan: !keepLatin && target.hasPrefix("zh"), keepLowercaseLatin: !verifyInlineLatin)
            guard TranslationLayout.needsTranslation(masked.text) else { continue }
            masks[i] = masked
            batch.append(masked.text)
        }
        guard !batch.isEmpty else { return TranslationOutput(text: text, bodies: bodies, lines: lines, source: source, target: target) }

        // Identical lines are translated once.
        var unique: [String] = []
        var slot: [String: Int] = [:]
        let order = batch.map { text -> Int in
            if let k = slot[text] { return k }
            slot[text] = unique.count; unique.append(text); return unique.count - 1
        }
        // Live preview: line bodies by batch position, updated as segments arrive.
        let batchLines: [Int] = lines.indices.filter { masks[$0] != nil }
        let live = LivePreview(lines: lines, bodies: bodies, batchLines: batchLines, masks: masks, order: order, source: source, target: target, report: progress)
        var segmentProgress: SegmentProgress? = nil
        if progress != nil { segmentProgress = { (index: Int, text: String) in live.segment(index, text) } }
        var translatedUnique = try await translator.translate(unique, from: source, to: target, progress: segmentProgress)
        if translatedUnique.count != unique.count { translatedUnique = try await translateEach(unique, translator, source, target) }
        let translated = order.map { $0 < translatedUnique.count ? translatedUnique[$0] : "" }

        var k = 0
        for i in lines.indices {
            guard let masked = masks[i] else { continue }
            let candidate = k < translated.count ? translated[k] : nil
            k += 1
            if let candidate, let restored = TranslationLayout.unmask(candidate, tokens: masked.tokens) {
                bodies[i] = restored
                continue
            }
            // A placeholder was lost or changed: translate the pieces around the tokens separately.
            bodies[i] = try await pieceFallback(masked, translator, source, target) ?? lines[i].body
        }
        bodies = bodies.map { TranslationLayout.fixPunctuationSpacing($0, source: source, target: target) }
        bodies = await repairLeftovers(bodies, lines: lines, masks: masks, translator, source, target)
        if verifyInlineLatin {
            for i in lines.indices where masks[i] != nil {
                if !TranslationLayout.preservedLatinWords(source: lines[i].body, translated: bodies[i]) {
                    let strictMask = TranslationLayout.mask(lines[i].body, keepLatin: true)
                    if let fallback = try? await pieceFallback(strictMask, translator, source, target) {
                        bodies[i] = TranslationLayout.fixPunctuationSpacing(fallback, source: source, target: target)
                    }
                }
            }
        }
        for i in lines.indices where masks[i] != nil {
            if TranslationLayout.isLowConfidence(source: lines[i].body, translated: bodies[i], sourceLang: source, targetLang: target) {
                bodies[i] = lines[i].body
            }
        }
        return TranslationOutput(text: TranslationLayout.assemble(lines, bodies: bodies), bodies: bodies, lines: lines, source: source, target: target)
    }

    /// Re-translates source-script runs left in translated lines, at most twice. A run that still fails,
    /// or whose retry throws, keeps its current text; the document translation itself never fails here.
    static func repairLeftovers(_ bodies: [String], lines: [TranslationLine], masks: [Int: MaskedText], _ translator: SegmentTranslator, _ source: String, _ target: String) async -> [String] {
        var bodies = bodies
        for _ in 0..<2 {
            var owners: [Int] = []
            var runs: [String] = []
            var ranges: [Int: [NSRange]] = [:]
            for i in bodies.indices where masks[i] != nil {
                let found = TranslationLayout.leftoverSourceRuns(in: bodies[i], target: target)
                guard !found.isEmpty else { continue }
                ranges[i] = found
                for r in found { owners.append(i); runs.append((bodies[i] as NSString).substring(with: r)) }
            }
            guard !runs.isEmpty else { break }
            guard let results = try? await translator.translate(runs, from: source, to: target), results.count == runs.count else { break }
            var byLine: [Int: [String]] = [:]
            for (n, owner) in owners.enumerated() {
                let result = results[n].trimmingCharacters(in: .whitespacesAndNewlines)
                // Keep the run when the retry returned nothing or still left source script behind.
                let stillLeftover = !TranslationLayout.leftoverSourceRuns(in: result, target: target).isEmpty
                byLine[owner, default: []].append(result.isEmpty || stillLeftover ? runs[n] : result)
            }
            for (i, replacements) in byLine { bodies[i] = TranslationLayout.replacing(bodies[i], runs: ranges[i] ?? [], with: replacements) }
        }
        return bodies
    }

    static func translateEach(_ batch: [String], _ translator: SegmentTranslator, _ source: String, _ target: String) async throws -> [String] {
        var out: [String] = []
        for segment in batch {
            let r = try await translator.translate([segment], from: source, to: target)
            out.append(r.count == 1 ? r[0] : segment)
        }
        return out
    }

    static func pieceFallback(_ masked: MaskedText, _ translator: SegmentTranslator, _ source: String, _ target: String) async throws -> String? {
        let pieces = TranslationLayout.pieces(of: masked.text, tokenCount: masked.tokens.count)
        let todo = pieces.indices.filter { TranslationLayout.hasLetters(pieces[$0]) }
        guard !todo.isEmpty else { return nil }
        let results = try await translator.translate(todo.map { pieces[$0] }, from: source, to: target)
        guard results.count == todo.count else { return nil }
        var translatedPieces = pieces
        for (n, index) in todo.enumerated() {
            // Keep the spacing that separated the piece from its neighbouring tokens.
            let original = pieces[index]
            let lead = original.prefix { $0 == " " || $0 == "\t" }
            let trail = original.reversed().prefix { $0 == " " || $0 == "\t" }
            translatedPieces[index] = lead + results[n].trimmingCharacters(in: .whitespaces) + String(trail.reversed())
        }
        return TranslationLayout.join(pieces: translatedPieces, masked: masked.text, tokens: masked.tokens)
    }
}

/// Collects segment results and turns them into document snapshots. Callbacks may arrive off the main thread.
final class LivePreview: @unchecked Sendable {
    private let lock = NSLock()
    private let lines: [TranslationLine]
    private var bodies: [String]
    private let batchLines: [Int]
    private let masks: [Int: MaskedText]
    private let order: [Int]
    private let source: String
    private let target: String
    private let report: (@Sendable (TranslationProgress) -> Void)?
    private var results: [Int: String] = [:]

    init(lines: [TranslationLine], bodies: [String], batchLines: [Int], masks: [Int: MaskedText], order: [Int], source: String, target: String, report: (@Sendable (TranslationProgress) -> Void)?) {
        self.lines = lines; self.bodies = bodies; self.batchLines = batchLines; self.masks = masks
        self.order = order; self.source = source; self.target = target; self.report = report
    }

    func segment(_ uniqueIndex: Int, _ text: String) {
        guard let report else { return }
        lock.lock()
        results[uniqueIndex] = text
        var current = bodies
        var pending = [Bool](repeating: false, count: lines.count)
        var done = 0
        // Reveal lines in document order: a later line that finished early stays a placeholder
        // until every line above it is done, so the card fills top to bottom.
        var inOrder = true
        for (k, lineIndex) in batchLines.enumerated() where k < order.count {
            if inOrder, let translated = results[order[k]], let masked = masks[lineIndex], let restored = TranslationLayout.unmask(translated, tokens: masked.tokens) {
                current[lineIndex] = TranslationLayout.fixPunctuationSpacing(restored, source: source, target: target)
                done += 1
            } else {
                inOrder = false
                pending[lineIndex] = true
            }
        }
        let snapshot = TranslationProgress(bodies: current, lines: lines, pending: pending, done: done, total: batchLines.count)
        lock.unlock()
        report(snapshot)
    }
}
