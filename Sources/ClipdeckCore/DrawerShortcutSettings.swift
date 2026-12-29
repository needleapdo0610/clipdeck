import Foundation

public extension CaptureShortcut {
    /// True when this shortcut is enabled and uses exactly this key and modifier set.
    func matches(keyCode: UInt32, modifiers: UInt32) -> Bool {
        let mask = cmdKey | shiftKey | optionKey | controlKey
        return enabled && self.keyCode == keyCode && self.modifiers & mask == modifiers & mask
    }
}

public extension QuickPasteModifier {
    var carbonMask: UInt32 {
        switch self {
        case .command: return cmdKey
        case .option: return optionKey
        case .control: return controlKey
        }
    }

    var symbol: String { CaptureShortcutFormatter.modifierString(for: carbonMask) }
}

public extension PlainTextModifier {
    var carbonMask: UInt32 {
        switch self {
        case .shift: return shiftKey
        case .option: return optionKey
        case .control: return controlKey
        }
    }

    var symbol: String { CaptureShortcutFormatter.modifierString(for: carbonMask) }
}

/// In-drawer modifiers for numbered paste (1–9) and plain-text paste.
public struct DrawerShortcutConfig: Equatable, Sendable {
    public var quickPasteModifier: QuickPasteModifier
    public var plainTextModifier: PlainTextModifier

    public static let `default` = DrawerShortcutConfig(quickPasteModifier: .command, plainTextModifier: .shift)

    public init(quickPasteModifier: QuickPasteModifier, plainTextModifier: PlainTextModifier) {
        self.quickPasteModifier = quickPasteModifier
        self.plainTextModifier = plainTextModifier
    }

    /// Numbered plain-text paste adds the plain-text modifier to the quick-paste one, so they must differ.
    public static func conflicts(quickPaste: QuickPasteModifier, plainText: PlainTextModifier) -> Bool {
        quickPaste.carbonMask == plainText.carbonMask
    }

    public var quickPasteMask: UInt32 { quickPasteModifier.carbonMask }
    public var quickPastePlainMask: UInt32 { quickPasteModifier.carbonMask | plainTextModifier.carbonMask }
    public var plainTextMask: UInt32 { plainTextModifier.carbonMask }
}

public extension ClipdeckSettings {
    static let hideIconNeedsShortcutWarning = "Set an opening shortcut before hiding the menu bar icon."
    static let clearShortcutNeedsIconWarning = "Show the menu bar icon before clearing the opening shortcut."

    /// Clears the opening shortcut. Returns a warning and changes nothing while the menu bar icon is hidden.
    mutating func clearDrawerShortcut() -> String? {
        guard !hideMenuBarIcon else { return Self.clearShortcutNeedsIconWarning }
        drawerShortcut.enabled = false
        return nil
    }

    /// Hiding the icon is refused while no opening shortcut is set, so the drawer stays reachable.
    mutating func setHideMenuBarIcon(_ hide: Bool) -> String? {
        if hide && !Self.canHideMenuBarIcon(drawerShortcut: drawerShortcut) {
            hideMenuBarIcon = false
            return Self.hideIconNeedsShortcutWarning
        }
        hideMenuBarIcon = hide
        return nil
    }

    /// Restores ⇧⌘V and the default paste modifiers. When ⇧⌘V is now used elsewhere, keeps the current
    /// opening shortcut and returns a warning.
    mutating func resetDrawerShortcuts(translation: TranslationSettings) -> String? {
        let fallback = Self.defaultDrawerShortcut
        quickPasteModifier = .command
        plainTextModifier = .shift
        switch DrawerShortcutValidator.validate(keyCode: fallback.keyCode, modifiers: fallback.modifiers, settings: self, translation: translation) {
        case .valid: drawerShortcut = fallback; return nil
        case .conflict(let name): return "⇧⌘V conflicts with \(name)"
        case .invalid(let reason): return reason
        }
    }
}

public enum DrawerShortcutValidator {
    /// ⌘V would also catch the ⌘V Clipdeck sends to paste; the others are system-wide editing and app shortcuts.
    static let reservedKeyCodes: Set<UInt32> = [9, 8, 7, 12, 13, 48]

    /// Validates a new global shortcut for opening the drawer against every other Clipdeck global shortcut.
    public static func validate(keyCode: UInt32, modifiers: UInt32, settings: ClipdeckSettings, translation: TranslationSettings) -> CaptureShortcutValidationResult {
        let mask = modifiers & (cmdKey | shiftKey | optionKey | controlKey)
        guard let formatted = CaptureShortcutFormatter.displayString(keyCode: keyCode, modifiers: mask), keyCode != 53 else { return .invalid(reason: "Unsupported key") }
        guard mask & (cmdKey | optionKey | controlKey) != 0 || CaptureShortcutFormatter.isFunctionKey(keyCode) else { return .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key") }
        if mask == cmdKey && reservedKeyCodes.contains(keyCode) { return .invalid(reason: "\(formatted) is reserved by macOS") }
        if keyCode == TranslationShortcut.codeShot.keyCode && mask == TranslationShortcut.codeShot.modifiers { return .conflict(with: "Code Shot (⇧⌘M)") }
        // Disabled and default capture shortcuts count too: re-enabling a capture or resetting captures
        // does not re-check the opening shortcut.
        let defaultCaptures = ScreenshotSettings()
        for action in CaptureShortcutAction.allCases {
            for var capture in [settings.screenshot[action], defaultCaptures[action]] {
                capture.enabled = true
                if capture.matches(keyCode: keyCode, modifiers: mask) { return .conflict(with: action.title) }
            }
        }
        let translate = translation.shortcut
        if translate.matches(keyCode: keyCode, modifiers: mask) { return .conflict(with: "Translate Selection (\(translate.displayString))") }
        // The translation shortcut plus ⌥ is also registered, to show the translation card.
        if translate.modifiers & optionKey == 0, translate.matches(keyCode: keyCode, modifiers: mask & ~optionKey), mask & optionKey != 0 {
            return .conflict(with: "Translation card")
        }
        return .valid(CaptureShortcut(keyCode: keyCode, modifiers: mask, displayString: formatted))
    }
}
