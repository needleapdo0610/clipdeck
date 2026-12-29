import Foundation
import Testing
@testable import ClipdeckCore

private let empty = ShortcutContext(searchIsEmpty: true, searchIsEditing: true)
private let typing = ShortcutContext(searchIsEmpty: false, searchIsEditing: true)
private let marked = ShortcutContext(searchIsEmpty: true, searchIsEditing: true, hasMarkedText: true)
private let digitCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

private func action(_ key: UInt16, cmd: Bool = false, shift: Bool = false, opt: Bool = false, ctrl: Bool = false,
                    context: ShortcutContext = empty, config: DrawerShortcutConfig = .default) -> DrawerShortcut {
    ShortcutDispatcher.action(keyCode: key, command: cmd, shift: shift, option: opt, control: ctrl, context: context, config: config)
}

private func decodeSettings(_ json: String) throws -> ClipdeckSettings {
    try JSONDecoder().decode(ClipdeckSettings.self, from: Data(json.utf8))
}

private func scratchDefaults() -> UserDefaults {
    let suite = "io.clipdeck.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@Suite("#13 Numbered plain-text paste")
struct NumberedPlainPasteTests {
    @Test("⌘1–9 paste and ⇧⌘1–9 paste as plain text by default")
    func defaults() {
        for (index, code) in digitCodes.enumerated() {
            #expect(action(code, cmd: true) == .quickPaste(index))
            #expect(action(code, cmd: true, shift: true) == .quickPastePlain(index))
        }
        #expect(action(18) == .none)
        #expect(action(18, shift: true) == .none)
        #expect(action(18, cmd: true, opt: true) == .none)
    }

    @Test("Custom modifiers replace the defaults exactly")
    func customModifiers() {
        let optionShift = DrawerShortcutConfig(quickPasteModifier: .option, plainTextModifier: .shift)
        #expect(action(18, opt: true, config: optionShift) == .quickPaste(0))
        #expect(action(18, shift: true, opt: true, config: optionShift) == .quickPastePlain(0))
        #expect(action(18, cmd: true, config: optionShift) == .none)

        let controlOption = DrawerShortcutConfig(quickPasteModifier: .control, plainTextModifier: .option)
        #expect(action(25, ctrl: true, config: controlOption) == .quickPaste(8))
        #expect(action(25, opt: true, ctrl: true, config: controlOption) == .quickPastePlain(8))
        #expect(action(25, cmd: true, shift: true, config: controlOption) == .none)
        #expect(action(36, opt: true, config: controlOption) == .pastePlain)
        #expect(action(36, shift: true, config: controlOption) == .none)

        let commandControl = DrawerShortcutConfig(quickPasteModifier: .command, plainTextModifier: .control)
        #expect(action(19, cmd: true, ctrl: true, config: commandControl) == .quickPastePlain(1))
        #expect(action(76, ctrl: true, config: commandControl) == .pastePlain)
    }

    @Test("Configured ⌥/⌃ does not enable other ⌥/⌃ shortcuts")
    func otherShortcutsStayStrict() {
        let optionQuick = DrawerShortcutConfig(quickPasteModifier: .option, plainTextModifier: .shift)
        #expect(action(31, cmd: true, opt: true, config: optionQuick) == .none)
        #expect(action(8, ctrl: true, config: optionQuick) == .none)
        #expect(action(36, cmd: true) == .none)
    }

    @Test("Marked IME text is never treated as a paste")
    func imeGuard() {
        #expect(action(18, cmd: true, context: marked) == .none)
        #expect(action(18, cmd: true, shift: true, context: marked) == .none)
        #expect(action(36, shift: true, context: marked) == .none)
        let optionQuick = DrawerShortcutConfig(quickPasteModifier: .option, plainTextModifier: .control)
        #expect(action(18, opt: true, context: marked, config: optionQuick) == .none)
    }

    @Test("Settings expose the configured modifiers")
    func settingsConfig() {
        var settings = ClipdeckSettings()
        #expect(settings.drawerShortcutConfig == .default)
        settings.quickPasteModifier = .control
        settings.plainTextModifier = .option
        #expect(settings.drawerShortcutConfig == DrawerShortcutConfig(quickPasteModifier: .control, plainTextModifier: .option))
    }
}

@Suite("#12 Paste destination")
struct PasteDestinationTests {
    @Test("Old settings decode with direct paste and new values round-trip")
    func codable() throws {
        let legacy = try decodeSettings(#"{"historyLimit":250,"pastePlainTextByDefault":true}"#)
        #expect(legacy.pasteDestination == .directPaste)
        #expect(legacy.historyLimit == 250)
        #expect(legacy.pastePlainTextByDefault)

        var settings = ClipdeckSettings()
        settings.pasteDestination = .copyOnly
        let decoded = try JSONDecoder().decode(ClipdeckSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.pasteDestination == .copyOnly)
        #expect(decoded == settings)
    }

    @Test("Unknown destination falls back without losing other settings")
    func unknownValue() throws {
        let settings = try decodeSettings(#"{"historyLimit":1000,"pasteDestination":"teleport"}"#)
        #expect(settings.pasteDestination == .directPaste)
        #expect(settings.historyLimit == 1000)
    }

    @Test("Save reports success and failure")
    func saveResult() {
        let defaults = scratchDefaults()
        var settings = ClipdeckSettings()
        settings.pasteDestination = .copyOnly
        #expect(settings.save(to: defaults))
        #expect(ClipdeckSettings.load(from: defaults).pasteDestination == .copyOnly)

        struct EncodeFailure: Error {}
        var changed = settings
        changed.pasteDestination = .directPaste
        #expect(!changed.save(to: defaults, encode: { _ in throw EncodeFailure() }))
        #expect(ClipdeckSettings.load(from: defaults).pasteDestination == .copyOnly)
    }

    @Test("Routing follows destination, plain text and Accessibility")
    func routing() {
        #expect(PasteRouter.outcome(destination: .copyOnly, plainText: false, accessibilityTrusted: true) == .copyOnly(toast: "Copied"))
        #expect(PasteRouter.outcome(destination: .copyOnly, plainText: true, accessibilityTrusted: false) == .copyOnly(toast: "Copied as plain text"))
        #expect(PasteRouter.outcome(destination: .directPaste, plainText: false, accessibilityTrusted: true) == .pasteIntoPreviousApp)
        #expect(PasteRouter.outcome(destination: .directPaste, plainText: true, accessibilityTrusted: false)
                == .activatePreviousApp(toast: "Copied — enable Accessibility in Settings for auto-paste"))
    }
}

@Suite("#16 Keyboard navigation")
struct KeyboardNavigationTests {
    @Test("⌘ arrows map to first, last and pinboard actions")
    func commandArrows() {
        #expect(action(126, cmd: true) == .moveFirst)
        #expect(action(125, cmd: true) == .moveLast)
        #expect(action(123, cmd: true) == .previousPinboard)
        #expect(action(124, cmd: true) == .nextPinboard)
        #expect(action(126, cmd: true, shift: true) == .none)
        #expect(action(123, cmd: true, opt: true) == .none)
    }

    @Test("Plain arrows keep their behavior and editing a search keeps ⌘ arrows for the caret")
    func existingArrows() {
        #expect(action(123) == .moveLeft)
        #expect(action(124) == .moveRight)
        #expect(action(123, context: typing) == .none)
        #expect(action(123, cmd: true, context: typing) == .none)
        let transform = ShortcutContext(searchIsEmpty: true, searchIsEditing: false, transformVisible: true)
        #expect(action(126, context: transform) == .transformUp)
        #expect(action(125, context: transform) == .transformDown)
        #expect(action(126, cmd: true, context: transform) == .moveFirst)
    }

    @Test("IME marked text blocks navigation")
    func imeGuard() {
        for key: UInt16 in [123, 124, 125, 126] {
            #expect(action(key, cmd: true, context: marked) == .none)
        }
    }

    @Test("First and last selection, including an empty list")
    func firstLast() {
        var state = DrawerState()
        state.setItemsCount(5)
        state.select(index: 2)
        state.selectLast()
        #expect(state.selectedIndex == 4)
        state.selectFirst()
        #expect(state.selectedIndex == 0)

        var none = DrawerState()
        none.setItemsCount(0)
        none.selectLast()
        #expect(none.selectedIndex == 0)
        none.selectFirst()
        #expect(none.selectedIndex == 0)
    }

    @Test("Pinboard cycling wraps through All in both directions")
    func cycling() {
        var state = DrawerState()
        state.setItemsCount(3)
        state.select(index: 2)
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: 1) == "a")
        #expect(state.selectedIndex == 0)
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: 1) == "b")
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: 1) == nil)
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: -1) == "b")
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: -1) == "a")
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: -1) == nil)
        #expect(state.cyclePinboard(pinboardIDs: ["a", "b"], delta: -4) == "b")
    }

    @Test("No pinboards or a deleted pinboard stay safe")
    func cyclingEdgeCases() {
        var state = DrawerState()
        #expect(state.cyclePinboard(pinboardIDs: [], delta: 1) == nil)
        #expect(state.cyclePinboard(pinboardIDs: [], delta: -1) == nil)
        state.activePinboardID = "gone"
        #expect(state.cyclePinboard(pinboardIDs: ["a"], delta: 1) == "a")
    }

    @Test("Cycling on repeat shortcut is off by default and decodes from old settings")
    func repeatSetting() throws {
        #expect(!ClipdeckSettings().cyclePinboardsOnRepeatShortcut)
        #expect(try !decodeSettings("{}").cyclePinboardsOnRepeatShortcut)
        var settings = ClipdeckSettings()
        settings.cyclePinboardsOnRepeatShortcut = true
        #expect(try JSONDecoder().decode(ClipdeckSettings.self, from: JSONEncoder().encode(settings)).cyclePinboardsOnRepeatShortcut)
    }
}

@Suite("#17 Customizable shortcuts")
struct CustomShortcutTests {
    @Test("Old settings migrate to ⇧⌘V and default modifiers")
    func migration() throws {
        let settings = try decodeSettings(#"{"historyLimit":500}"#)
        #expect(settings.drawerShortcut == CaptureShortcut(keyCode: 9, modifiers: 768, displayString: "⇧⌘V"))
        #expect(settings.drawerShortcut.enabled)
        #expect(settings.quickPasteModifier == .command)
        #expect(settings.plainTextModifier == .shift)
        #expect(!settings.hideMenuBarIcon)
    }

    @Test("Opening shortcut rejects screenshot, translation and Code Shot shortcuts")
    func drawerConflicts() {
        let settings = ClipdeckSettings()
        let translation = TranslationSettings()
        func check(_ key: UInt32, _ modifiers: UInt32, _ s: ClipdeckSettings? = nil) -> CaptureShortcutValidationResult {
            DrawerShortcutValidator.validate(keyCode: key, modifiers: modifiers, settings: s ?? settings, translation: translation)
        }
        #expect(check(19, 768) == .conflict(with: "Region Capture"))
        #expect(check(37, 768) == .conflict(with: "Translate Selection (⇧⌘L)"))
        #expect(check(37, 768 | optionKey) == .conflict(with: "Translation card"))
        #expect(check(46, 768) == .conflict(with: "Code Shot (⇧⌘M)"))
        #expect(check(0, 0) == .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key"))
        #expect(check(9, 768) == .valid(ClipdeckSettings.defaultDrawerShortcut))
        if case .valid(let shortcut) = check(11, cmdKey | optionKey) { #expect(shortcut.displayString == "⌥⌘B") } else { Issue.record("Expected ⌥⌘B to be valid") }
        #expect(check(9, cmdKey) == .invalid(reason: "⌘V is reserved by macOS"))
        #expect(check(8, cmdKey) == .invalid(reason: "⌘C is reserved by macOS"))

        // Re-enabling or resetting captures does not re-check the opening shortcut, so their keys stay taken.
        var disabled = settings
        disabled.screenshot.regionCapture.enabled = false
        #expect(check(19, 768, disabled) == .conflict(with: "Region Capture"))
        var moved = settings
        moved.screenshot.windowCapture = CaptureShortcut(keyCode: 0, modifiers: cmdKey | optionKey, displayString: "⌥⌘A")
        #expect(check(20, 768, moved) == .conflict(with: "Window Capture"))
    }

    @Test("Other validators use the configured opening shortcut")
    func validatorsFollowDrawerShortcut() {
        let moved = CaptureShortcut(keyCode: 11, modifiers: cmdKey | optionKey, displayString: "⌥⌘B")
        #expect(CaptureShortcutValidator.validate(keyCode: 11, modifiers: cmdKey | optionKey, for: .regionCapture, in: ScreenshotSettings(), drawerShortcut: moved)
                == .conflict(with: "Toggle Clipdeck drawer (⌥⌘B)"))
        if case .valid = CaptureShortcutValidator.validate(keyCode: 9, modifiers: 768, for: .regionCapture, in: ScreenshotSettings(), drawerShortcut: moved) {} else { Issue.record("⇧⌘V should be free once the drawer moved") }
        #expect(TranslationShortcut.validate(keyCode: 11, modifiers: cmdKey | optionKey, screenshots: ScreenshotSettings(), drawerShortcut: moved)
                == .conflict(with: "Toggle Clipdeck drawer (⌥⌘B)"))
        var cleared = moved
        cleared.enabled = false
        if case .valid = TranslationShortcut.validate(keyCode: 11, modifiers: cmdKey | optionKey, screenshots: ScreenshotSettings(), drawerShortcut: cleared) {} else { Issue.record("A cleared drawer shortcut should not conflict") }
        var translation = TranslationSettings()
        translation.shortcut = CaptureShortcut(keyCode: 11, modifiers: cmdKey | optionKey, displayString: "⌥⌘B")
        #expect(TranslationShortcut.conflicts(translation: translation, screenshots: ScreenshotSettings(), drawerShortcut: moved))
        #expect(!TranslationShortcut.conflicts(translation: translation, screenshots: ScreenshotSettings(), drawerShortcut: cleared))

        // Translation also registers its shortcut plus ⌥, which must not take the opening shortcut.
        #expect(TranslationShortcut.validate(keyCode: 11, modifiers: cmdKey, screenshots: ScreenshotSettings(), drawerShortcut: moved)
                == .conflict(with: "Toggle Clipdeck drawer (⌥⌘B)"))
        translation.shortcut = CaptureShortcut(keyCode: 11, modifiers: cmdKey, displayString: "⌘B")
        #expect(TranslationShortcut.conflicts(translation: translation, screenshots: ScreenshotSettings(), drawerShortcut: moved))
    }

    @Test("Quick-paste and plain-text modifiers must differ")
    func modifierConflicts() {
        #expect(DrawerShortcutConfig.conflicts(quickPaste: .option, plainText: .option))
        #expect(DrawerShortcutConfig.conflicts(quickPaste: .control, plainText: .control))
        #expect(!DrawerShortcutConfig.conflicts(quickPaste: .command, plainText: .shift))
        #expect(!DrawerShortcutConfig.conflicts(quickPaste: .option, plainText: .control))
        #expect(!DrawerShortcutConfig.conflicts(quickPaste: .command, plainText: .option))
    }

    @Test("Clearing and resetting the opening shortcut")
    func clearAndReset() {
        var settings = ClipdeckSettings()
        settings.quickPasteModifier = .option
        settings.plainTextModifier = .control
        #expect(settings.clearDrawerShortcut() == nil)
        #expect(!settings.drawerShortcut.enabled)

        #expect(settings.resetDrawerShortcuts(translation: TranslationSettings()) == nil)
        #expect(settings.drawerShortcut == ClipdeckSettings.defaultDrawerShortcut)
        #expect(settings.drawerShortcutConfig == .default)

        var taken = ClipdeckSettings()
        taken.drawerShortcut = CaptureShortcut(keyCode: 11, modifiers: cmdKey | optionKey, displayString: "⌥⌘B")
        taken.screenshot.regionCapture = CaptureShortcut(keyCode: 9, modifiers: 768, displayString: "⇧⌘V")
        #expect(taken.resetDrawerShortcuts(translation: TranslationSettings()) == "⇧⌘V conflicts with Region Capture")
        #expect(taken.drawerShortcut.keyCode == 11)
    }
}

@Suite("#18 Open target")
struct ClipOpenTargetTests {
    let media = URL(fileURLWithPath: "/tmp/clipdeck-media", isDirectory: true)

    @Test("Web links open, other schemes are rejected")
    func links() {
        for text in ["https://example.com/a", "http://example.com"] {
            let item = ClipItem(kind: .link, contentHash: text, textContent: text, title: "")
            #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media) == .url(URL(string: text)!))
        }
        for text in ["javascript:alert(1)", "file:///etc/hosts", "data:text/html,<b>x</b>"] {
            let item = ClipItem(kind: .link, contentHash: text, textContent: text, title: "")
            #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media) == .unsupported)
        }
    }

    @Test("Files resolve when present and report the missing path otherwise")
    func files() {
        let item = ClipItem(kind: .file, contentHash: "f", textContent: "", title: "", filePaths: ["/Users/me/report.pdf", "/Users/me/other.txt"])
        #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media, fileExists: { $0 == "/Users/me/report.pdf" }) == .file(URL(fileURLWithPath: "/Users/me/report.pdf")))
        #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media, fileExists: { _ in false }) == .missingFile("/Users/me/report.pdf"))
        let noPaths = ClipItem(kind: .file, contentHash: "g", textContent: "", title: "")
        #expect(ClipOpenTarget.resolve(for: noPaths, mediaDirectory: media) == .unsupported)
    }

    @Test("Stored images resolve inside the media folder")
    func images() {
        let stored = media.appendingPathComponent("abc.png")
        let item = ClipItem(kind: .image, contentHash: "i", textContent: "", title: "", imagePath: stored.path)
        #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media, fileExists: { $0 == stored.path }) == .file(stored))
        #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media, fileExists: { _ in false }) == .missingFile(stored.path))
        let outside = ClipItem(kind: .image, contentHash: "j", textContent: "", title: "", imagePath: "/etc/abc.png")
        #expect(ClipOpenTarget.resolve(for: outside, mediaDirectory: media, fileExists: { _ in true }) == .file(stored))
    }

    @Test("Plain text has nothing to open")
    func plainText() {
        let item = ClipItem(kind: .text, contentHash: "t", textContent: "https://example.com", title: "")
        #expect(ClipOpenTarget.resolve(for: item, mediaDirectory: media) == .unsupported)
        #expect(ClipOpenResolution.unsupported.openableURL == nil)
        #expect(ClipOpenResolution.missingFile("/x").openableURL == nil)
    }
}

@Suite("#4 Menu bar")
struct MenuBarTests {
    @Test("Right-click and Control-click show the menu; left-click toggles")
    func clickRouting() {
        #expect(!MenuBarClickRouter.shouldShowMenu(isRightClick: false, controlPressed: false))
        #expect(MenuBarClickRouter.shouldShowMenu(isRightClick: true, controlPressed: false))
        #expect(MenuBarClickRouter.shouldShowMenu(isRightClick: false, controlPressed: true))
    }

    @Test("The icon can only be hidden while an opening shortcut is set")
    func hideIcon() {
        var shortcut = ClipdeckSettings.defaultDrawerShortcut
        #expect(ClipdeckSettings.canHideMenuBarIcon(drawerShortcut: shortcut))
        shortcut.enabled = false
        #expect(!ClipdeckSettings.canHideMenuBarIcon(drawerShortcut: shortcut))

        var settings = ClipdeckSettings()
        #expect(settings.setHideMenuBarIcon(true) == nil)
        #expect(settings.hideMenuBarIcon)
        #expect(settings.clearDrawerShortcut() == ClipdeckSettings.clearShortcutNeedsIconWarning)
        #expect(settings.drawerShortcut.enabled)

        #expect(settings.setHideMenuBarIcon(false) == nil)
        #expect(settings.clearDrawerShortcut() == nil)
        #expect(settings.setHideMenuBarIcon(true) == ClipdeckSettings.hideIconNeedsShortcutWarning)
        #expect(!settings.hideMenuBarIcon)
    }
}
