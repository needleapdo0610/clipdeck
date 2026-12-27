import Foundation

public enum SelectionCaptureResult: Equatable { case text(String), needsAccessibility, none }
public protocol SelectionPasteboard {
    associatedtype Snapshot
    func snapshot() -> Snapshot
    func copySelection() -> Bool
    func copiedText() -> String?
    func restore(_ snapshot: Snapshot)
}
public enum SelectionCapture {
    public static func resolve<P: SelectionPasteboard>(axText: String?, trusted: Bool, pasteboard: P) -> SelectionCaptureResult {
        if let axText, !axText.isEmpty { return .text(axText) }
        guard trusted else { return .needsAccessibility }
        let snapshot = pasteboard.snapshot()
        guard pasteboard.copySelection() else { return .none }
        let text = pasteboard.copiedText()
        pasteboard.restore(snapshot)
        guard let text, !text.isEmpty else { return .none }
        return .text(text)
    }
}
public enum TextShortcutAction { case copySelection, selectAll, existing }
public enum TextShortcutRouter {
    public static func action(keyCode: UInt16, commandOnly: Bool, textViewFocused: Bool, selectionLength: Int) -> TextShortcutAction {
        guard commandOnly && textViewFocused else { return .existing }
        if keyCode == 8 && selectionLength > 0 { return .copySelection }
        if keyCode == 0 { return .selectAll }
        return .existing
    }
}
public enum CodeShotHotkey {
    public static func conflicts(keyCode: UInt32 = 46, modifiers: UInt32 = 768, settings: ScreenshotSettings) -> Bool {
        let mask = cmdKey | shiftKey | optionKey | controlKey
        if keyCode == drawerShortcutKeyCode && modifiers & mask == drawerShortcutModifiers { return true }
        return CaptureShortcutAction.allCases.contains { let s = settings[$0]; return s.enabled && s.keyCode == keyCode && s.modifiers & mask == modifiers & mask }
    }
}
