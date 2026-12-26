
import Testing
@testable import ClipdeckCore

@Suite("ShortcutDispatcher")
struct ShortcutDispatcherTests {
    let empty = ShortcutContext(searchIsEmpty: true, searchIsEditing: true)
    let typing = ShortcutContext(searchIsEmpty: false, searchIsEditing: true)

    @Test("Return and shift-return paste")
    func pasteKeys() {
        #expect(ShortcutDispatcher.action(keyCode: 36, command: false, shift: false, context: empty) == .paste)
        #expect(ShortcutDispatcher.action(keyCode: 76, command: false, shift: false, context: typing) == .paste)
        #expect(ShortcutDispatcher.action(keyCode: 36, command: false, shift: true, context: empty) == .pastePlain)
        #expect(ShortcutDispatcher.action(keyCode: 76, command: false, shift: true, context: empty) == .pastePlain)
    }

    @Test("Command digits use hardware key codes")
    func quickPaste() {
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, code) in codes.enumerated() {
            #expect(ShortcutDispatcher.action(keyCode: code, command: true, shift: false, context: empty) == .quickPaste(index))
        }
    }

    @Test("Command-C copies the clip unless search text is selected")
    func copyKey() {
        let selected = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, searchHasSelection: true)
        #expect(ShortcutDispatcher.action(keyCode: 8, command: true, shift: false, context: empty) == .copyClip)
        #expect(ShortcutDispatcher.action(keyCode: 8, command: true, shift: false, context: typing) == .copyClip)
        #expect(ShortcutDispatcher.action(keyCode: 8, command: true, shift: false, context: selected) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 36, command: false, shift: false, context: selected) == .paste)
        #expect(ShortcutDispatcher.action(keyCode: 8, command: false, shift: false, context: empty) == .none)
    }

    @Test("Command-O opens the selected link")
    func openLinkKey() {
        #expect(ShortcutDispatcher.action(keyCode: 31, command: true, shift: false, context: empty) == .openLink)
        #expect(ShortcutDispatcher.action(keyCode: 31, command: false, shift: false, context: empty) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 31, command: true, shift: true, context: empty) == .none)
    }

    @Test("Command-K uses hardware key code 40")
    func transformKey() {
        #expect(ShortcutDispatcher.action(keyCode: 40, command: true, shift: false, context: empty) == .transform)
    }

    @Test("Space previews unless editing a non-empty search")
    func spacePreview() {
        #expect(ShortcutDispatcher.action(keyCode: 49, command: false, shift: false, context: empty) == .preview)
        #expect(ShortcutDispatcher.action(keyCode: 49, command: false, shift: false, context: typing) == .none)
        let selected = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, cardSelectedForPreview: true)
        #expect(ShortcutDispatcher.action(keyCode: 49, command: false, shift: false, context: selected) == .preview)
        let open = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, previewVisible: true)
        #expect(ShortcutDispatcher.action(keyCode: 49, command: false, shift: false, context: open) == .preview)
    }

    @Test("Delete depends on whether search text is being edited")
    func deleteKeys() {
        #expect(ShortcutDispatcher.action(keyCode: 51, command: false, shift: false, context: empty) == .deleteClip)
        #expect(ShortcutDispatcher.action(keyCode: 117, command: false, shift: false, context: empty) == .deleteClip)
        #expect(ShortcutDispatcher.action(keyCode: 51, command: false, shift: false, context: typing) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 51, command: true, shift: false, context: typing) == .deleteClip)
        let notEditing = ShortcutContext(searchIsEmpty: false, searchIsEditing: false)
        #expect(ShortcutDispatcher.action(keyCode: 51, command: false, shift: false, context: notEditing) == .deleteClip)
    }

    @Test("Arrows navigate cards and transforms")
    func arrows() {
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: false, context: empty) == .moveLeft)
        #expect(ShortcutDispatcher.action(keyCode: 124, command: false, shift: false, context: empty) == .moveRight)
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: false, context: typing) == .none)
        let transform = ShortcutContext(searchIsEmpty: true, searchIsEditing: false, transformVisible: true)
        #expect(ShortcutDispatcher.action(keyCode: 126, command: false, shift: false, context: transform) == .transformUp)
        #expect(ShortcutDispatcher.action(keyCode: 125, command: false, shift: false, context: transform) == .transformDown)
    }

    @Test("Escape is recognized and marked text is left to the IME")
    func escapeAndIME() {
        #expect(ShortcutDispatcher.action(keyCode: 53, command: false, shift: false, context: empty) == .escape)
        let marked = ShortcutContext(searchIsEmpty: true, searchIsEditing: true, hasMarkedText: true)
        #expect(ShortcutDispatcher.action(keyCode: 36, command: false, shift: false, context: marked) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 49, command: false, shift: false, context: marked) == .none)
    }
}
