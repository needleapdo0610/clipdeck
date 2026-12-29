import Foundation

/// Validates HEX color input for the color editor.
public enum ColorValidator {
    /// Accepts `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without `#`, and returns uppercase
    /// `#RRGGBB` or `#RRGGBBAA`. Returns nil for anything else.
    public static func normalizedHex(_ input: String) -> String? {
        var hex = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        switch hex.count {
        case 3:
            return "#" + hex.map { "\($0)\($0)" }.joined().uppercased()
        case 6, 8:
            return "#" + hex.uppercased()
        default:
            return nil
        }
    }

    public static func isValid(_ input: String) -> Bool {
        normalizedHex(input) != nil
    }

    /// HEX for sRGB components in 0...1; alpha below 1 adds the AA pair.
    public static func hex(red: Double, green: Double, blue: Double, alpha: Double = 1) -> String {
        ColorValue(red: red, green: green, blue: blue, alpha: alpha).hexString
    }
}
