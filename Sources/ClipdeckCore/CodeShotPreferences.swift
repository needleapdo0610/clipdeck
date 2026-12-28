import Foundation

/// Code Shot settings that carry over to the next window. The language always starts at Auto.
public struct CodeShotPreferences: Equatable, Sendable {
    public var theme: CodeTheme
    public var backdrop: CanvasFillStyle
    public var padding: CodePadding
    public var lineNumbers: Bool
    public var windowFrame: Bool

    public init(theme: CodeTheme, backdrop: CanvasFillStyle, padding: CodePadding, lineNumbers: Bool, windowFrame: Bool) {
        self.theme = theme; self.backdrop = backdrop; self.padding = padding; self.lineNumbers = lineNumbers; self.windowFrame = windowFrame
    }

    public static let defaults = CodeShotPreferences(theme: .midnight, backdrop: .rustStone, padding: .m, lineNumbers: false, windowFrame: true)

    private enum Key {
        static let theme = "codeShot.theme", backdrop = "codeShot.backdrop", padding = "codeShot.padding"
        static let lineNumbers = "codeShot.lineNumbers", windowFrame = "codeShot.windowFrame"
    }

    public static func load(from defaults: UserDefaults = .standard) -> CodeShotPreferences {
        let fallback = Self.defaults
        // Auto is not offered as a Code Shot backdrop.
        let backdrop = defaults.string(forKey: Key.backdrop).flatMap(CanvasFillStyle.init(rawValue:)).flatMap { $0 == .auto ? nil : $0 }
        return CodeShotPreferences(
            theme: defaults.string(forKey: Key.theme).flatMap(CodeTheme.init(rawValue:)) ?? fallback.theme,
            backdrop: backdrop ?? fallback.backdrop,
            padding: defaults.string(forKey: Key.padding).flatMap(CodePadding.init(rawValue:)) ?? fallback.padding,
            lineNumbers: defaults.object(forKey: Key.lineNumbers) as? Bool ?? fallback.lineNumbers,
            windowFrame: defaults.object(forKey: Key.windowFrame) as? Bool ?? fallback.windowFrame)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(theme.rawValue, forKey: Key.theme)
        defaults.set(backdrop.rawValue, forKey: Key.backdrop)
        defaults.set(padding.rawValue, forKey: Key.padding)
        defaults.set(lineNumbers, forKey: Key.lineNumbers)
        defaults.set(windowFrame, forKey: Key.windowFrame)
    }
}
