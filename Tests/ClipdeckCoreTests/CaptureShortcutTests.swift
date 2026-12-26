import Testing
@testable import ClipdeckCore

@Suite struct CaptureShortcutTests {
    @Test func formatting() {
        #expect(CaptureShortcutFormatter.keySymbol(for: 0) == "A")
        #expect(CaptureShortcutFormatter.keySymbol(for: 49) == "␣")
        #expect(CaptureShortcutFormatter.keySymbol(for: 117) == "⌦")
        #expect(CaptureShortcutFormatter.keySymbol(for: 123) == "←")
        #expect(CaptureShortcutFormatter.keySymbol(for: 56) == nil)
        #expect(CaptureShortcutFormatter.modifierString(for: cmdKey | shiftKey | optionKey | controlKey) == "⌃⌥⇧⌘")
        #expect(CaptureShortcutFormatter.displayString(keyCode: 122, modifiers: cmdKey) == "⌘F1")
        #expect(CaptureShortcutFormatter.isFunctionKey(90))
    }
    @Test func validation() {
        let settings = ScreenshotSettings()
        func check(_ key: UInt32, _ modifiers: UInt32) -> CaptureShortcutValidationResult { CaptureShortcutValidator.validate(keyCode: key, modifiers: modifiers, for: .regionCapture, in: settings) }
        #expect(check(53, cmdKey) == .invalid(reason: "Unsupported key"))
        #expect(check(0, 0) == .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key"))
        #expect(check(0, shiftKey) == .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key"))
        for modifiers in [cmdKey, optionKey, controlKey] { if case .valid = check(0, modifiers) {} else { Issue.record("Expected valid modifier") } }
        if case .valid = check(122, 0) {} else { Issue.record("Expected valid function key") }
        #expect(check(9, cmdKey | shiftKey) == .conflict(with: "Toggle Clipdeck drawer (⇧⌘V)"))
        if case .valid(let shortcut) = check(0, cmdKey | 0x80000000) { #expect(shortcut.modifiers == cmdKey) } else { Issue.record("Expected masked modifiers") }
        #expect(check(20, cmdKey | shiftKey) == .conflict(with: "Window Capture"))
        var disabled = settings; disabled.windowCapture.enabled = false
        if case .valid = CaptureShortcutValidator.validate(keyCode: 20, modifiers: 768, for: .regionCapture, in: disabled) {} else { Issue.record("Disabled shortcut should not conflict") }
        if case .valid = check(19, 768) {} else { Issue.record("Own shortcut should not conflict") }
    }
    @Test func reset() {
        var settings = ScreenshotSettings(); settings.regionCapture.enabled = false; settings.windowCapture.keyCode = 0; settings.saveFolderPath = "folder"
        settings.resetShortcutsToDefaults(); let defaults = ScreenshotSettings()
        for action in CaptureShortcutAction.allCases { #expect(settings[action] == defaults[action]) }
        #expect(settings.saveFolderPath == "folder")
    }
}
