import Foundation

public enum LinkURL {
    /// Returns the URL only for http/https links with a host, so other schemes never get opened.
    public static func validated(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

extension ClipItem {
    public var openableURL: URL? {
        kind == .link ? LinkURL.validated(textContent) : nil
    }
}
