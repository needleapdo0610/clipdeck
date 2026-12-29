import Foundation

/// Pure decisions for replacing a selection with its translation, shared by the AX write and the paste fallback.
public enum ReplaceObservation: Equatable, Sendable {
    /// The target text changed and now holds the translation (or no longer holds the original selection).
    case replaced
    /// The target text and selection are the same as before.
    case unchanged
    /// The target does not expose enough accessibility state to tell.
    case unknown
}

public enum ReplaceFailure: Equatable, Sendable {
    case accessibilityDenied
    case selectionLost
    case sourceNotFrontmost
    case eventNotPosted
    case pasteUnchanged

    /// Shown to the user; the translation is left on the clipboard in every failure.
    public var message: String {
        switch self {
        case .accessibilityDenied:
            return "Clipdeck needs Accessibility access to replace the selection. The translation is on the clipboard."
        case .selectionLost:
            return "The original selection is gone, so nothing was replaced. The translation is on the clipboard."
        case .sourceNotFrontmost:
            return "The app with the selection did not come back to the front. The translation is on the clipboard."
        case .eventNotPosted:
            return "Could not send the paste shortcut. The translation is on the clipboard."
        case .pasteUnchanged:
            return "The app did not replace the selection. The translation is on the clipboard."
        }
    }
}

public enum ReplaceRoute: Equatable, Sendable {
    case done
    case paste
    case fail(ReplaceFailure)
}

public enum ReplaceFlow {
    /// Compares the target before and after a write or paste.
    public static func observe(originalSelection: String, translation: String,
                               valueBefore: String?, valueAfter: String?, selectionAfter: String?) -> ReplaceObservation {
        if let before = valueBefore, let after = valueAfter {
            if before != after {
                if after.contains(translation) { return .replaced }
                // Changed, but the translation is not visible as plain text. Treat it as unchanged only if the
                // original selection is still present and still selected.
                return after.contains(originalSelection) && selectionAfter == originalSelection ? .unchanged : .replaced
            }
            if let selectionAfter, selectionAfter == translation, translation != originalSelection { return .replaced }
            return .unchanged
        }
        guard let selectionAfter else { return .unknown }
        if selectionAfter == translation, translation != originalSelection { return .replaced }
        if selectionAfter == originalSelection { return .unchanged }
        // An empty selection afterwards is the usual caret state, but also what a dropped selection looks like.
        return .unknown
    }

    /// After trying the AX selected-text write. Only a verified change finishes; anything else falls back to paste.
    public static func afterAXWrite(attempted: Bool, observation: ReplaceObservation) -> ReplaceRoute {
        attempted && observation == .replaced ? .done : .paste
    }

    /// Before pasting: the selection must still be the original one, or restorable to it.
    public static func selectionState(original: String, current: String?, restored: String?) -> ReplaceFailure? {
        if let current, !current.isEmpty, current != original {
            if let restored, restored == original { return nil }
            return .selectionLost
        }
        return nil
    }

    /// After posting the paste shortcut.
    public static func afterPaste(sourceFrontmost: Bool, posted: Bool, observation: ReplaceObservation) -> ReplaceRoute {
        if !sourceFrontmost { return .fail(.sourceNotFrontmost) }
        if !posted { return .fail(.eventNotPosted) }
        switch observation {
        case .replaced, .unknown: return .done
        case .unchanged: return .fail(.pasteUnchanged)
        }
    }
}
