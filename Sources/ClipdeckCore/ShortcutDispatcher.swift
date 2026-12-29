
import Foundation

public enum DrawerShortcut: Equatable, Sendable {
    case paste
    case copyClip
    case openLink
    case pastePlain
    case quickPaste(Int)
    case quickPastePlain(Int)
    case preview
    case transform
    case deleteClip
    case moveLeft
    case moveRight
    case moveFirst
    case moveLast
    case previousPinboard
    case nextPinboard
    case transformUp
    case transformDown
    case editLabels
    case createItem
    case editItem
    case undo
    case extendSelectionLeft
    case extendSelectionRight
    case selectAll
    case createPinboard
    case focusSearch
    case toggleSearchFocus
    case jumpToOriginal
    case escape
    case none
}

public struct ShortcutContext: Equatable, Sendable {
    public var searchIsEmpty: Bool
    public var searchIsEditing: Bool
    public var searchHasSelection: Bool
    public var hasMarkedText: Bool
    public var previewVisible: Bool
    public var transformVisible: Bool
    public var cardSelectedForPreview: Bool

    public init(
        searchIsEmpty: Bool,
        searchIsEditing: Bool,
        searchHasSelection: Bool = false,
        hasMarkedText: Bool = false,
        previewVisible: Bool = false,
        transformVisible: Bool = false,
        cardSelectedForPreview: Bool = false
    ) {
        self.searchIsEmpty = searchIsEmpty
        self.searchIsEditing = searchIsEditing
        self.searchHasSelection = searchHasSelection
        self.hasMarkedText = hasMarkedText
        self.previewVisible = previewVisible
        self.transformVisible = transformVisible
        self.cardSelectedForPreview = cardSelectedForPreview
    }
}

/// Maps hardware key codes to drawer actions so shortcuts work under Zhuyin and other IMEs.
public enum ShortcutDispatcher {
    /// keyCode for ⌘1 through ⌘9.
    public static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    /// keyCode for keypad 1 through 9.
    public static let keypadDigitKeyCodes: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92]

    public static func action(
        keyCode: UInt16,
        command: Bool,
        shift: Bool,
        option: Bool = false,
        control: Bool = false,
        context: ShortcutContext,
        config: DrawerShortcutConfig = .default
    ) -> DrawerShortcut {
        if context.hasMarkedText { return .none }

        // Numbered and Return paste match the exact configured modifier set, which may include ⌥ or ⌃.
        let pressed = (command ? cmdKey : 0) | (shift ? shiftKey : 0) | (option ? optionKey : 0) | (control ? controlKey : 0)
        if let index = digitKeyCodes.firstIndex(of: keyCode) ?? keypadDigitKeyCodes.firstIndex(of: keyCode) {
            if pressed == config.quickPasteMask { return .quickPaste(index) }
            if pressed == config.quickPastePlainMask { return .quickPastePlain(index) }
        }
        if keyCode == 36 || keyCode == 76 {
            if pressed == 0 { return .paste }
            if pressed == config.plainTextMask { return .pastePlain }
            return .none
        }

        if option || control { return .none }

        if keyCode == 53 && !command && !shift {
            return .escape
        }

        // ⌘F (key code 3) focuses the search field; the drawer opens the filter menu when it already is.
        if command && !shift && keyCode == 3 {
            return .focusSearch
        }

        // Tab (key code 48) moves focus between the search field and the cards; marked text returned .none above.
        if !command && !shift && keyCode == 48 {
            return .toggleSearchFocus
        }

        // ⌘G (key code 5) shows a search result in its original list.
        if command && !shift && keyCode == 5 {
            return .jumpToOriginal
        }

        if command && !shift && keyCode == 8 {
            return context.searchHasSelection ? .none : .copyClip
        }

        // ⌘O (key code 31)
        if command && !shift && keyCode == 31 {
            return .openLink
        }

        if command && !shift && keyCode == 40 {
            return .transform
        }

        // ⌘R (key code 15)
        if command && !shift && keyCode == 15 {
            return .editLabels
        }

        // ⌘N (key code 45) creates a text or link clip.
        if command && !shift && keyCode == 45 {
            return .createItem
        }

        // ⇧⌘N (key code 45) creates a pinboard.
        if command && shift && keyCode == 45 {
            return .createPinboard
        }

        // ⌘A (key code 0) selects every card; a non-empty search being edited keeps text selection.
        if command && !shift && keyCode == 0 {
            return (!context.searchIsEditing || context.searchIsEmpty) ? .selectAll : .none
        }

        // ⌘E (key code 14) edits the selected clip's content.
        if command && !shift && keyCode == 14 {
            return .editItem
        }

        // ⌘Z (key code 6) undoes the last drawer change; a non-empty search being edited keeps text undo.
        if command && !shift && keyCode == 6 {
            return (!context.searchIsEditing || context.searchIsEmpty) ? .undo : .none
        }

        if keyCode == 49 && !command && !shift {
            if context.searchIsEmpty || !context.searchIsEditing || context.cardSelectedForPreview || context.previewVisible {
                return .preview
            }
            return .none
        }

        // ⌘⌫ always deletes the selected clip.
        if command && keyCode == 51 {
            return .deleteClip
        }

        // ⌫ / forward delete removes the selected clip unless the user is editing a non-empty search.
        if !command && !shift && (keyCode == 51 || keyCode == 117) {
            if !context.searchIsEmpty && context.searchIsEditing {
                return .none
            }
            return .deleteClip
        }

        // ⌘↑ ⌘↓ jump to the first or last card; ⌘← ⌘→ switch pinboards. Editing a search keeps caret movement.
        if command && !shift && (123...126).contains(keyCode) {
            if !context.searchIsEmpty && context.searchIsEditing && !context.cardSelectedForPreview {
                return .none
            }
            switch keyCode {
            case 126: return .moveFirst
            case 125: return .moveLast
            case 123: return .previousPinboard
            default: return .nextPinboard
            }
        }

        if !command && !shift && keyCode == 123 {
            if !context.searchIsEmpty && context.searchIsEditing && !context.cardSelectedForPreview {
                return .none
            }
            return .moveLeft
        }
        if !command && !shift && keyCode == 124 {
            if !context.searchIsEmpty && context.searchIsEditing && !context.cardSelectedForPreview {
                return .none
            }
            return .moveRight
        }

        // ⇧← ⇧→ extend the card selection; editing a search keeps text selection.
        if !command && shift && (keyCode == 123 || keyCode == 124) {
            if !context.searchIsEmpty && context.searchIsEditing && !context.cardSelectedForPreview {
                return .none
            }
            return keyCode == 123 ? .extendSelectionLeft : .extendSelectionRight
        }

        if !command && !shift && context.transformVisible && keyCode == 126 {
            return .transformUp
        }
        if !command && !shift && context.transformVisible && keyCode == 125 {
            return .transformDown
        }

        return .none
    }
}
