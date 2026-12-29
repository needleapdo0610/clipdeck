import Foundation
import NaturalLanguage

// MARK: - Settings

public enum TranslationEngine: String, Codable, CaseIterable, Sendable {
    case onDevice, openAICompatible, anthropic, gemini
    public var title: String {
        switch self {
        case .onDevice: return "Apple On-Device"
        case .openAICompatible: return "OpenAI-compatible"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        }
    }
    public var defaultModel: String {
        switch self {
        case .onDevice: return ""
        case .openAICompatible: return "gpt-4o-mini"
        case .anthropic: return "claude-haiku-4-5"
        case .gemini: return "gemini-2.5-flash-lite"
        }
    }
    public var defaultBaseURL: String { self == .openAICompatible ? "https://api.openai.com/v1" : "" }
}

public struct TranslationLanguage: Equatable, Sendable {
    public let code: String
    public let name: String
    public let englishName: String
    public static let all: [TranslationLanguage] = [
        .init(code: "en", name: "English", englishName: "English"),
        .init(code: "zh-Hant", name: "繁體中文", englishName: "Traditional Chinese"),
        .init(code: "zh-Hans", name: "简体中文", englishName: "Simplified Chinese"),
        .init(code: "ja", name: "日本語", englishName: "Japanese"),
        .init(code: "ko", name: "한국어", englishName: "Korean"),
        .init(code: "fr", name: "Français", englishName: "French"),
        .init(code: "de", name: "Deutsch", englishName: "German"),
        .init(code: "es", name: "Español", englishName: "Spanish"),
        .init(code: "it", name: "Italiano", englishName: "Italian"),
        .init(code: "pt", name: "Português", englishName: "Portuguese"),
        .init(code: "vi", name: "Tiếng Việt", englishName: "Vietnamese"),
        .init(code: "th", name: "ไทย", englishName: "Thai"),
        .init(code: "id", name: "Indonesia", englishName: "Indonesian"),
    ]
    public static func named(_ code: String) -> TranslationLanguage { all.first { $0.code == code } ?? all[0] }
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public static let defaultsKey = "io.clipdeck.translation.v1"
    public var languageA = "en"
    public var languageB = "zh-Hant"
    public var engine: TranslationEngine = .onDevice
    public var baseURL = ""
    public var model = ""
    public var shortcut = CaptureShortcut(keyCode: 37, modifiers: 768, displayString: "⇧⌘L")

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TranslationSettings()
        languageA = try c.decodeIfPresent(String.self, forKey: .languageA) ?? d.languageA
        languageB = try c.decodeIfPresent(String.self, forKey: .languageB) ?? d.languageB
        engine = try c.decodeIfPresent(TranslationEngine.self, forKey: .engine) ?? d.engine
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        shortcut = try c.decodeIfPresent(CaptureShortcut.self, forKey: .shortcut) ?? d.shortcut
    }

    public var effectiveModel: String { model.isEmpty ? engine.defaultModel : model }
    public var effectiveBaseURL: String { baseURL.isEmpty ? engine.defaultBaseURL : baseURL }

    public static func load(from defaults: UserDefaults = .standard) -> TranslationSettings {
        guard let data = defaults.data(forKey: defaultsKey), let s = try? JSONDecoder().decode(TranslationSettings.self, from: data) else { return TranslationSettings() }
        return s
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

public enum TranslationShortcut {
    /// Code Shot is fixed at ⇧⌘M.
    public static let codeShot = (keyCode: UInt32(46), modifiers: UInt32(768))

    public static func validate(keyCode: UInt32, modifiers: UInt32, screenshots: ScreenshotSettings, drawerShortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut) -> CaptureShortcutValidationResult {
        let mask = modifiers & (cmdKey | shiftKey | optionKey | controlKey)
        guard let formatted = CaptureShortcutFormatter.displayString(keyCode: keyCode, modifiers: mask), keyCode != 53 else { return .invalid(reason: "Unsupported key") }
        guard mask & (cmdKey | optionKey | controlKey) != 0 || CaptureShortcutFormatter.isFunctionKey(keyCode) else { return .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key") }
        if drawerShortcut.matches(keyCode: keyCode, modifiers: mask) || drawerShortcut.matches(keyCode: keyCode, modifiers: mask | optionKey) {
            return .conflict(with: "Toggle Clipdeck drawer (\(drawerShortcut.displayString))")
        }
        if keyCode == codeShot.keyCode && mask == codeShot.modifiers { return .conflict(with: "Code Shot (⇧⌘M)") }
        for action in CaptureShortcutAction.allCases {
            let other = screenshots[action]
            if other.enabled && other.keyCode == keyCode && other.modifiers & (cmdKey | shiftKey | optionKey | controlKey) == mask { return .conflict(with: action.title) }
        }
        return .valid(CaptureShortcut(keyCode: keyCode, modifiers: mask, displayString: formatted))
    }

    /// True when another Clipdeck shortcut already uses the translation shortcut.
    public static func conflicts(translation: TranslationSettings, screenshots: ScreenshotSettings, drawerShortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut) -> Bool {
        let s = translation.shortcut
        guard s.enabled else { return false }
        let mask = cmdKey | shiftKey | optionKey | controlKey
        if drawerShortcut.matches(keyCode: s.keyCode, modifiers: s.modifiers) || drawerShortcut.matches(keyCode: s.keyCode, modifiers: s.modifiers | optionKey) { return true }
        if s.keyCode == codeShot.keyCode && s.modifiers & mask == codeShot.modifiers { return true }
        return CaptureShortcutAction.allCases.contains { let o = screenshots[$0]; return o.enabled && o.keyCode == s.keyCode && o.modifiers & mask == s.modifiers & mask }
    }
}

// MARK: - Direction

public enum TranslationDirection {
    /// Picks the side of the pair the text is written in and returns (source, target).
    public static func resolve(text: String, languageA: String, languageB: String) -> (source: String, target: String) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 5)
        let a = score(languageA, hypotheses), b = score(languageB, hypotheses)
        // Mixed notes with many Latin identifiers are often misread as English; Han characters decide.
        let zhA = languageA.hasPrefix("zh"), zhB = languageB.hasPrefix("zh")
        if zhA != zhB {
            var han = 0, latin = 0
            for u in text.unicodeScalars {
                if (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) { han += 1 }
                else if (65...90).contains(u.value) || (97...122).contains(u.value) { latin += 1 }
            }
            if han >= 3 && Double(han) / Double(han + latin) >= 0.15 {
                return zhA ? (languageA, languageB) : (languageB, languageA)
            }
        }
        if a == 0 && b == 0 {
            // Neither side recognized (e.g. only identifiers): use script to decide.
            let hasHan = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
            let chineseA = languageA.hasPrefix("zh"), chineseB = languageB.hasPrefix("zh")
            if hasHan && chineseB && !chineseA { return (languageB, languageA) }
            if hasHan && chineseA && !chineseB { return (languageA, languageB) }
            if !hasHan && chineseA && !chineseB { return (languageB, languageA) }
        }
        return b > a ? (languageB, languageA) : (languageA, languageB)
    }

    static func score(_ code: String, _ hypotheses: [NLLanguage: Double]) -> Double {
        if code.hasPrefix("zh") {
            return hypotheses.filter { $0.key.rawValue.hasPrefix("zh") }.values.reduce(0, +)
        }
        return hypotheses[NLLanguage(rawValue: code)] ?? 0
    }
}
