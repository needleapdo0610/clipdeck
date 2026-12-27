import Foundation
import Testing
@testable import ClipdeckCore

private final class FakeBoard: SelectionPasteboard {
    var items: [[String: Data]] = [["text": Data("old".utf8), "custom": Data([1, 2])], ["other": Data([3])]]
    var changes = true
    var text: String? = "copied"
    var copied = false
    var restored = false
    func snapshot() -> [[String: Data]] { items }
    func copySelection() -> Bool { copied = true; if changes { items = [["text": Data("new".utf8)]] }; return changes }
    func copiedText() -> String? { text }
    func restore(_ snapshot: [[String: Data]]) { restored = true; items = snapshot }
}
@Test func selectionCaptureChoicesAndRestore() {
    let board = FakeBoard(), original = board.items
    #expect(SelectionCapture.resolve(axText: "AX", trusted: false, pasteboard: board) == .text("AX"))
    #expect(!board.copied)
    #expect(SelectionCapture.resolve(axText: nil, trusted: false, pasteboard: board) == .needsAccessibility)
    #expect(SelectionCapture.resolve(axText: "", trusted: true, pasteboard: board) == .text("copied"))
    #expect(board.restored && board.items == original)
    board.items = []; board.text = nil; board.restored = false
    #expect(SelectionCapture.resolve(axText: nil, trusted: true, pasteboard: board) == .none)
    #expect(board.restored && board.items.isEmpty)
    board.changes = false; board.restored = false
    #expect(SelectionCapture.resolve(axText: nil, trusted: true, pasteboard: board) == .none)
    #expect(!board.restored)
}
@Test func textShortcutRoutingUsesPhysicalKeys() {
    #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: true, textViewFocused: true, selectionLength: 2) == .copySelection)
    #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: true, textViewFocused: true, selectionLength: 0) == .existing)
    #expect(TextShortcutRouter.action(keyCode: 0, commandOnly: true, textViewFocused: true, selectionLength: 0) == .selectAll)
    #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: false, textViewFocused: true, selectionLength: 2) == .existing)
    #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: true, textViewFocused: false, selectionLength: 2) == .existing)
}
@Test func codeShotHotkeyConflicts() {
    var settings = ScreenshotSettings()
    #expect(!CodeShotHotkey.conflicts(settings: settings))
    #expect(CodeShotHotkey.conflicts(keyCode: drawerShortcutKeyCode, settings: settings))
    for action in CaptureShortcutAction.allCases {
        var candidate = settings[action]; candidate.keyCode = 46; candidate.modifiers = 768; candidate.enabled = true
        settings[action] = candidate
        #expect(CodeShotHotkey.conflicts(settings: settings))
        candidate.enabled = false; settings[action] = candidate
        #expect(!CodeShotHotkey.conflicts(settings: settings))
    }
}
