import Foundation

/// How several selected clips are written to the pasteboard in one paste or copy.
public enum BulkPastePlan: Equatable, Sendable {
    /// Text, code, links and colors joined by newlines. `notice` is set when images or files were left out.
    case joinedText(text: String, notice: String?)
    /// Images and files written as separate pasteboard items.
    case separateMedia([ClipItem])
    case single(ClipItem)
    case empty
}

public enum BulkPastePlanner {
    public static func plan(for items: [ClipItem]) -> BulkPastePlan {
        guard let first = items.first else { return .empty }
        guard items.count > 1 else { return .single(first) }

        let textual = items.filter { !isMedia($0) }
        let media = items.filter(isMedia)
        if textual.isEmpty { return .separateMedia(media) }

        let text = textual.map(\.textContent).joined(separator: "\n")
        guard !media.isEmpty else { return .joinedText(text: text, notice: nil) }
        let noun = media.count == 1 ? "the image or file" : "the \(media.count) images and files"
        return .joinedText(text: text, notice: "Pasted text only. Drag \(noun) in separately.")
    }

    static func isMedia(_ item: ClipItem) -> Bool {
        item.kind == .image || item.kind == .file
    }
}
