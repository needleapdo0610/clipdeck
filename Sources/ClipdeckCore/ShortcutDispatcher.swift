
import Foundation

public enum DrawerShortcut: Equatable, Sendable {
    case paste
    case copyClip
    case openLink
    case pastePlain
    case quickPaste(Int)
    case preview
    case transform
    case deleteClip
    case moveLeft
    case moveRight
    case transformUp
    case transformDown
    case editLabels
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

    public static func action(
        keyCode: UInt16,
        command: Bool,
        shift: Bool,
        option: Bool = false,
        control: Bool = false,
        context: ShortcutContext
    ) -> DrawerShortcut {
        if context.hasMarkedText { return .none }
        if option || control { return .none }

        if keyCode == 53 && !command && !shift {
            return .escape
        }

        if keyCode == 36 || keyCode == 76 {
            if command { return .none }
            return shift ? .pastePlain : .paste
        }

        if command && !shift, let index = digitKeyCodes.firstIndex(of: keyCode) {
            return .quickPaste(index)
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

        if !command && !shift && context.transformVisible && keyCode == 126 {
            return .transformUp
        }
        if !command && !shift && context.transformVisible && keyCode == 125 {
            return .transformDown
        }

        return .none
    }
}
