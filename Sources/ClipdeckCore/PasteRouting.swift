import Foundation

/// What the drawer does after a clip has been written to the pasteboard.
public enum PasteOutcome: Equatable, Sendable {
    /// Leave the clip on the clipboard, dismiss the drawer and confirm with a toast.
    case copyOnly(toast: String)
    /// Return to the previous app and send ⌘V.
    case pasteIntoPreviousApp
    /// Return to the previous app but explain why ⌘V cannot be sent.
    case activatePreviousApp(toast: String)
}

public enum PasteRouter {
    public static let accessibilityToast = "Copied — enable Accessibility in Settings for auto-paste"

    public static func outcome(destination: PasteDestination, plainText: Bool, accessibilityTrusted: Bool) -> PasteOutcome {
        switch destination {
        case .copyOnly:
            return .copyOnly(toast: plainText ? "Copied as plain text" : "Copied")
        case .directPaste:
            return accessibilityTrusted ? .pasteIntoPreviousApp : .activatePreviousApp(toast: accessibilityToast)
        }
    }
}

public enum MenuBarClickRouter {
    /// Right-click or Control-click opens the menu; a plain click toggles the drawer.
    public static func shouldShowMenu(isRightClick: Bool, controlPressed: Bool) -> Bool {
        isRightClick || controlPressed
    }
}
