import Foundation

/// Limits and sanitizing for the RTF and HTML kept beside a text clip.
public enum RichTextSupport {
    /// Larger rich data is dropped and the clip keeps only its plain text.
    public static let maxRichDataBytes = 512 * 1024

    public static func boundedRTF(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty, data.count <= maxRichDataBytes else { return nil }
        return data
    }

    /// Removes active content and remote resource references so rendering the HTML never runs
    /// scripts or fetches anything from the network.
    public static func sanitizeHTML(_ html: String?) -> String? {
        guard let html, !html.isEmpty, html.utf8.count <= maxRichDataBytes else { return nil }
        var result = html
        for pattern in removalPatterns {
            result = pattern.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }

    private static let removalPatterns: [NSRegularExpression] = [
        #"<(script|iframe|object)\b[^>]*>.*?</\1\s*>"#,
        // An unclosed element would otherwise survive with its whole body.
        #"<(script|iframe|object)\b[^>]*>"#,
        #"</(script|iframe|object)\s*>"#,
        #"<(embed|link|meta)\b[^>]*>"#,
        // A whitespace boundary keeps ordinary text such as "conversion=5" intact.
        #"\s+on[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
        #"\s+(src|srcset)\s*=\s*("\s*(https?:|//)[^"]*"|'\s*(https?:|//)[^']*'|(https?:|//)[^\s>]+)"#
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
}
