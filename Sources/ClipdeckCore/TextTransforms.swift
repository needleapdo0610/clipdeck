import Foundation

public enum TransformKind: String, CaseIterable, Identifiable, Sendable {
    case jsonPrettyPrint
    case jsonMinify
    case stripTrackingParams
    case urlDecode
    case urlEncode
    case stripFormatting
    case trimWhitespace
    case uppercase
    case lowercase
    case camelCase
    case snakeCase
    case base64Encode
    case base64Decode

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jsonPrettyPrint: return "Pretty-Print JSON"
        case .jsonMinify: return "Minify JSON"
        case .stripTrackingParams: return "Strip URL Tracking Params"
        case .urlDecode: return "URL Decode"
        case .urlEncode: return "URL Encode"
        case .stripFormatting: return "Plain Text (Strip Control Chars)"
        case .trimWhitespace: return "Trim & Normalize Whitespace"
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .camelCase: return "camelCase"
        case .snakeCase: return "snake_case"
        case .base64Encode: return "Base64 Encode"
        case .base64Decode: return "Base64 Decode"
        }
    }

    public var symbolName: String {
        switch self {
        case .jsonPrettyPrint, .jsonMinify: return "curlybraces"
        case .stripTrackingParams, .urlDecode, .urlEncode: return "link"
        case .stripFormatting: return "text.badge.minus"
        case .trimWhitespace: return "scissors"
        case .uppercase, .lowercase, .camelCase, .snakeCase: return "textformat"
        case .base64Encode, .base64Decode: return "lock.doc"
        }
    }
}

public enum TextTransforms {
    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "igshid", "mc_cid", "mc_eid",
        "si", "spm", "ref", "ref_src", "ref_url", "yclid", "_hsenc", "_hsmi"
    ]

    public static func apply(_ kind: TransformKind, to input: String) -> String? {
        switch kind {
        case .jsonPrettyPrint:
            return formatJSON(input, pretty: true)
        case .jsonMinify:
            return formatJSON(input, pretty: false)
        case .stripTrackingParams:
            return stripURLTracking(input)
        case .urlDecode:
            return input.removingPercentEncoding
        case .urlEncode:
            return input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        case .stripFormatting:
            let cleaned = input
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .replacingOccurrences(of: "\u{200B}", with: "")
            return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        case .trimWhitespace:
            let lines = input
                .replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in
                    line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
                }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        case .uppercase:
            return input.uppercased()
        case .lowercase:
            return input.lowercased()
        case .camelCase:
            return toCamelCase(input)
        case .snakeCase:
            return toSnakeCase(input)
        case .base64Encode:
            return Data(input.utf8).base64EncodedString()
        case .base64Decode:
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters]),
                  let decoded = String(data: data, encoding: .utf8) else { return nil }
            return decoded
        }
    }

    public static func applicableTransforms(for input: String) -> [(kind: TransformKind, output: String)] {
        var prioritized: [TransformKind] = []
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) && formatJSON(trimmed, pretty: true) != nil {
            prioritized.append(contentsOf: [.jsonPrettyPrint, .jsonMinify])
        }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            prioritized.append(contentsOf: [.stripTrackingParams, .urlDecode, .urlEncode])
        }

        for kind in TransformKind.allCases where !prioritized.contains(kind) {
            prioritized.append(kind)
        }

        var results: [(TransformKind, String)] = []
        for kind in prioritized {
            if let out = apply(kind, to: input), !out.isEmpty, out != input {
                results.append((kind, out))
            }
        }
        return results
    }

    private static func formatJSON(_ input: String, pretty: Bool) -> String? {
        guard let data = input.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty {
            options.insert(.prettyPrinted)
        }
        guard let outData = try? JSONSerialization.data(withJSONObject: object, options: options),
              let outStr = String(data: outData, encoding: .utf8) else {
            return nil
        }
        return outStr
    }

    private static func stripURLTracking(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let items = components.queryItems, !items.isEmpty else {
            return trimmed
        }
        let filtered = items.filter { item in
            let key = item.name.lowercased()
            if key.hasPrefix("utm_") { return false }
            return !trackingParams.contains(key)
        }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.string ?? trimmed
    }

    private static func splitWords(_ input: String) -> [String] {
        var expanded = ""
        let chars = Array(input)
        for i in 0..<chars.count {
            let c = chars[i]
            if i > 0 && c.isUppercase && chars[i - 1].isLowercase {
                expanded.append(" ")
            }
            expanded.append(c)
        }
        return expanded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func toCamelCase(_ input: String) -> String {
        let words = splitWords(input)
        guard let first = words.first else { return input }
        let rest = words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
        return ([first.lowercased()] + rest).joined()
    }

    private static func toSnakeCase(_ input: String) -> String {
        let words = splitWords(input)
        guard !words.isEmpty else { return input }
        return words.map { $0.lowercased() }.joined(separator: "_")
    }
}
