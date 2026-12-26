import Foundation

public struct CaptureShortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var enabled: Bool
    public var displayString: String

    public init(keyCode: UInt32, modifiers: UInt32, enabled: Bool = true, displayString: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.enabled = enabled; self.displayString = displayString
    }
}

public struct ScreenshotSettings: Codable, Equatable, Sendable {
    public var regionCapture = CaptureShortcut(keyCode: 19, modifiers: 768, displayString: "⇧⌘2")
    public var windowCapture = CaptureShortcut(keyCode: 20, modifiers: 768, displayString: "⇧⌘3")
    public var scrollingCapture = CaptureShortcut(keyCode: 1, modifiers: 2816, displayString: "⌥⇧⌘S")
    public var ocrCapture = CaptureShortcut(keyCode: 31, modifiers: 2816, displayString: "⌥⇧⌘O")
    public var saveFolderPath = ""
    public var filenameTemplate = "Screenshot %Y-%m-%d at %H.%M.%S"
    public init() {}
}

public enum FilenameTemplateFormatter {
    public static func format(template: String, date: Date, fileExtension: String = "png", timeZone: TimeZone = .current) -> String {
        let formats: [Character: String] = ["Y":"yyyy", "y":"yy", "m":"MM", "d":"dd", "H":"HH", "I":"hh", "M":"mm", "S":"ss", "p":"a", "a":"EEE", "A":"EEEE"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        var result = ""
        var chars = template.makeIterator()
        while let char = chars.next() {
            if char == "%", let next = chars.next() {
                if let pattern = formats[next] { formatter.dateFormat = pattern; result += formatter.string(from: date) }
                else if next == "%" { result += "%" }
                else { result += "%\(next)" }
            } else { result.append(char) }
        }
        result = result.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-").replacingOccurrences(of: ":", with: "-")
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". /\\:"))
        return ext.isEmpty ? result : "\(result).\(ext.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-"))"
    }
}
