import Foundation

/// Translates a batch of plain strings from source to target, returning the same count in the same order.
public protocol SegmentTranslator: Sendable {
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String]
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
    public static func translate(_ text: String, settings: TranslationSettings, using translator: SegmentTranslator, direction: (source: String, target: String)? = nil) async throws -> TranslationOutput {
        let (source, target) = direction ?? TranslationDirection.resolve(text: text, languageA: settings.languageA, languageB: settings.languageB)
        let lines = TranslationLayout.split(text)
        // Latin words embedded in Chinese text are names or terms; keep them. English source text must stay translatable.
        let keepLatin = source.hasPrefix("zh")
        var bodies = lines.map(\.body)
        var masks: [Int: MaskedText] = [:]
        var batch: [String] = []
        for (i, line) in lines.enumerated() where line.translatable {
            // "[Yesterday / 昨天完成事項]" already names the section in both languages; translating it would duplicate one side.
            if TranslationLayout.isBilingualHeading(line.body, source: source, target: target) { continue }
            let masked = TranslationLayout.mask(line.body, keepLatin: keepLatin, keepHan: !keepLatin && target.hasPrefix("zh"))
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
        var translatedUnique = try await translator.translate(unique, from: source, to: target)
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
        return TranslationOutput(text: TranslationLayout.assemble(lines, bodies: bodies), bodies: bodies, lines: lines, source: source, target: target)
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
