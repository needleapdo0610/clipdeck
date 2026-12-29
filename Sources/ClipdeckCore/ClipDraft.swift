import Foundation

public enum ClipDraftError: Error, LocalizedError, Equatable {
    case empty
    case invalidURL
    case invalidColor

    public var errorDescription: String? {
        switch self {
        case .empty: return "Enter some content to save."
        case .invalidURL: return "Enter a valid http or https URL."
        case .invalidColor: return "Enter a HEX color such as #88C0D0."
        }
    }
}

/// Validated content from the clip and color editors (#33, #34, #37), classified the same way as captured clips.
public struct ClipDraft: Equatable, Sendable {
    public let kind: ClipKind
    public let textContent: String
    public let title: String
    public let subtitle: String
    public let urlHost: String?
    public let codeLanguage: String?
    public let colorHex: String?
    public let rtfData: Data?
    public let htmlData: String?

    /// Same hash the clipboard monitor uses, so a created clip and a later copy of the same text are one clip.
    public static func contentHash(forText text: String) -> String {
        DatabaseStore.sha256Hex("text:\(text)")
    }

    public var contentHash: String { Self.contentHash(forText: textContent) }

    /// Free text; it may classify as text, code, link or color. Formatting is kept for text, code and links.
    public static func text(_ text: String, rtfData: Data? = nil, htmlData: String? = nil) throws -> ClipDraft {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClipDraftError.empty }
        let classified = ContentClassifier.classify(text: text)
        let keepsFormatting = classified.kind != .color
        return ClipDraft(
            classified,
            textContent: text,
            rtfData: keepsFormatting ? RichTextSupport.boundedRTF(rtfData) : nil,
            htmlData: keepsFormatting ? RichTextSupport.sanitizeHTML(htmlData) : nil
        )
    }

    public static func link(_ text: String) throws -> ClipDraft {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClipDraftError.empty }
        let classified = ContentClassifier.classify(text: trimmed)
        guard classified.kind == .link else { throw ClipDraftError.invalidURL }
        return ClipDraft(classified, textContent: trimmed, rtfData: nil, htmlData: nil)
    }

    public static func color(_ hex: String) throws -> ClipDraft {
        guard let normalized = ColorValidator.normalizedHex(hex) else { throw ClipDraftError.invalidColor }
        let classified = ContentClassifier.classify(text: normalized)
        guard classified.kind == .color else { throw ClipDraftError.invalidColor }
        return ClipDraft(classified, textContent: normalized, rtfData: nil, htmlData: nil)
    }

    private init(_ classified: ClassificationResult, textContent: String, rtfData: Data?, htmlData: String?) {
        kind = classified.kind
        self.textContent = textContent
        title = classified.title
        subtitle = classified.subtitle
        urlHost = classified.urlHost
        codeLanguage = classified.codeLanguage
        colorHex = classified.colorHex
        self.rtfData = rtfData
        self.htmlData = htmlData
    }

    /// True when saving would not change the clip.
    public func matches(_ item: ClipItem) -> Bool {
        kind == item.kind && textContent == item.textContent && colorHex == item.colorHex
            && rtfData == item.rtfData && htmlData == item.htmlData
    }

    public func makeItem(now: Date = Date()) -> ClipItem {
        ClipItem(
            kind: kind,
            contentHash: contentHash,
            textContent: textContent,
            title: title,
            subtitle: subtitle,
            urlHost: urlHost,
            codeLanguage: codeLanguage,
            colorHex: colorHex,
            byteSize: textContent.utf8.count,
            createdAt: now,
            updatedAt: now,
            rtfData: rtfData,
            htmlData: htmlData
        )
    }
}

extension DatabaseStore {
    /// Saves an edited draft over the clip in place; see `updateClipContent`.
    public func updateClipContent(clipID: String, draft: ClipDraft) throws {
        try updateClipContent(
            clipID: clipID,
            kind: draft.kind,
            textContent: draft.textContent,
            title: draft.title,
            contentHash: draft.contentHash,
            rtfData: draft.rtfData,
            htmlData: draft.htmlData,
            colorHex: draft.colorHex,
            subtitle: draft.subtitle,
            urlHost: draft.urlHost,
            codeLanguage: draft.codeLanguage
        )
    }
}
