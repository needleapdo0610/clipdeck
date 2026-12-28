import Foundation
import CoreGraphics

// MARK: - Editability

/// Accessibility facts about the focused element, gathered by the app and decided here so the rule is testable.
public struct AXEditFacts: Equatable, Sendable {
    public var role: String?
    public var subrole: String?
    /// nil when the app does not answer the settable query.
    public var selectedTextSettable: Bool?
    public var valueSettable: Bool?
    /// The "AXEditable" attribute exposed by some web views; nil when absent.
    public var editableAttribute: Bool?

    public init(role: String? = nil, subrole: String? = nil, selectedTextSettable: Bool? = nil, valueSettable: Bool? = nil, editableAttribute: Bool? = nil) {
        self.role = role
        self.subrole = subrole
        self.selectedTextSettable = selectedTextSettable
        self.valueSettable = valueSettable
        self.editableAttribute = editableAttribute
    }
}

public enum Editability: Equatable, Sendable {
    /// Replace the selection in place.
    case editable
    /// Show the translation card; Replace stays disabled.
    case readOnly
    /// Show the translation card; Replace is offered because the target might accept edits.
    case uncertain
}

public enum TranslationEditability {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let readOnlyRoles: Set<String> = ["AXStaticText", "AXWebArea", "AXLink", "AXHeading", "AXCell", "AXImage", "AXButton", "AXList", "AXOutline", "AXTable", "AXRow"]

    /// nil facts mean Accessibility could not describe the focused element.
    public static func decide(_ facts: AXEditFacts?) -> Editability {
        guard let f = facts else { return .uncertain }
        if f.editableAttribute == true { return .editable }
        if f.selectedTextSettable == true { return .editable }
        let role = f.role ?? ""
        if textRoles.contains(role) {
            // A text control whose selected text is not settable can still take pasted text (some editors).
            if f.selectedTextSettable == false && f.valueSettable == false { return .readOnly }
            return .editable
        }
        if f.editableAttribute == false { return .readOnly }
        if readOnlyRoles.contains(role) && f.selectedTextSettable != true { return .readOnly }
        if f.selectedTextSettable == false && f.valueSettable != true { return .readOnly }
        return .uncertain
    }
}

// MARK: - Card placement

public enum TranslationCardPlacement {
    public static let gap: CGFloat = 8
    public static let margin: CGFloat = 8

    /// Screen containing most of the selection, else the one containing the mouse, else the first screen.
    public static func screen(for selection: CGRect?, mouse: CGPoint, screens: [CGRect]) -> CGRect {
        guard !screens.isEmpty else { return .zero }
        if let s = selection, s.width >= 0, s.height > 0 {
            let best = screens.max { a, b in area(a.intersection(s)) < area(b.intersection(s)) }
            if let best, area(best.intersection(s)) > 0 { return best }
            let center = CGPoint(x: s.midX, y: s.midY)
            if let hit = screens.first(where: { $0.contains(center) }) { return hit }
        }
        return screens.first { $0.contains(mouse) } ?? screens[0]
    }

    static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : max(0, r.width) * max(0, r.height) }

    /// Maximum card size for a screen.
    public static func maxSize(screen: CGRect, maxWidth: CGFloat = 520, maxHeightFraction: CGFloat = 0.6) -> CGSize {
        CGSize(width: min(maxWidth, max(120, screen.width - 2 * margin)), height: max(80, screen.height * maxHeightFraction))
    }

    /// Places the card below the selection, otherwise above, otherwise beside it, never covering it when space allows.
    /// Result is clamped inside the screen. Cocoa coordinates (origin bottom-left).
    public static func frame(selection: CGRect?, mouse: CGPoint, size: CGSize, screen: CGRect) -> CGRect {
        let bounds = screen.insetBy(dx: margin, dy: margin)
        let w = min(size.width, bounds.width), h = min(size.height, bounds.height)
        var anchor: CGRect
        if let s = selection, s.height > 0, !s.isNull {
            anchor = s
        } else {
            anchor = CGRect(x: mouse.x, y: mouse.y - 8, width: 1, height: 16)
        }
        var origin: CGPoint
        if anchor.minY - gap - h >= bounds.minY {
            origin = CGPoint(x: anchor.minX, y: anchor.minY - gap - h)
        } else if anchor.maxY + gap + h <= bounds.maxY {
            origin = CGPoint(x: anchor.minX, y: anchor.maxY + gap)
        } else if anchor.maxX + gap + w <= bounds.maxX {
            origin = CGPoint(x: anchor.maxX + gap, y: anchor.maxY - h)
        } else if anchor.minX - gap - w >= bounds.minX {
            origin = CGPoint(x: anchor.minX - gap - w, y: anchor.maxY - h)
        } else {
            // No side fits: use the larger vertical side and clamp.
            let below = anchor.minY - bounds.minY, above = bounds.maxY - anchor.maxY
            origin = below >= above ? CGPoint(x: anchor.minX, y: bounds.minY) : CGPoint(x: anchor.minX, y: bounds.maxY - h)
        }
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - w)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - h)
        return CGRect(origin: origin, size: CGSize(width: w, height: h))
    }
}

// MARK: - Modifier release

public enum ModifierRelease {
    public static let shift: UInt64 = 0x0002_0000
    public static let control: UInt64 = 0x0004_0000
    public static let option: UInt64 = 0x0008_0000
    public static let command: UInt64 = 0x0010_0000
    public static let mask: UInt64 = shift | control | option | command

    public static func anyHeld(_ flags: UInt64) -> Bool { flags & mask != 0 }

    /// Polls until no modifier is held or the timeout passes. Returns true when released.
    /// Clock, flags and sleeping are injected so the logic is testable.
    public static func wait(timeout: TimeInterval = 0.25, interval: TimeInterval = 0.01,
                            flags: () -> UInt64, now: () -> TimeInterval, sleep: (TimeInterval) -> Void) -> Bool {
        let start = now()
        while anyHeld(flags()) {
            if now() - start >= timeout { return false }
            sleep(interval)
        }
        return true
    }
}

// MARK: - Session reuse bookkeeping

/// Keeps one warm object (a translation session) per language pair.
public final class PairCache<Value> {
    private var store: [String: Value] = [:]
    public private(set) var creations = 0
    public init() {}

    static func key(_ source: String, _ target: String) -> String { source + ">" + target }

    public func value(source: String, target: String, make: () -> Value) -> Value {
        let k = Self.key(source, target)
        if let v = store[k] { return v }
        let v = make()
        creations += 1
        store[k] = v
        return v
    }

    public func removeAll() { store.removeAll() }
    public var count: Int { store.count }
}

// MARK: - Outcomes

public enum TranslationOutcomeMessage {
    public static func providerFallback(status: Int?) -> String {
        if let status, status == 401 || status == 403 { return "AI provider rejected the API key, used on-device translation" }
        if let status { return "AI provider error \(status), used on-device translation" }
        return "AI provider unavailable, used on-device translation"
    }
}

// MARK: - Card dismissal and clamping

public enum TranslationCardDismissal {
    public enum Trigger: Equatable, Sendable { case escape, closeButton, clickOutside, clickInside }

    /// The card closes only on Esc while it is key or the pointer is over it, or on the close button.
    public static func closes(on trigger: Trigger, cardIsKey: Bool, pointerOverCard: Bool) -> Bool {
        switch trigger {
        case .escape: return cardIsKey || pointerOverCard
        case .closeButton: return true
        case .clickOutside, .clickInside: return false
        }
    }
}

extension TranslationCardPlacement {
    /// Keeps a dragged card reachable: it stays fully inside the screen that holds most of it.
    public static func clamp(_ frame: CGRect, screens: [CGRect]) -> CGRect {
        guard !screens.isEmpty else { return frame }
        let best = screens.max { a, b in area(a.intersection(frame)) < area(b.intersection(frame)) } ?? screens[0]
        let target: CGRect
        if area(best.intersection(frame)) > 0 {
            target = best
        } else {
            // Completely off every screen: use the nearest screen.
            target = screens.min { a, b in distance(a, frame) < distance(b, frame) } ?? best
        }
        let bounds = target.insetBy(dx: margin, dy: margin)
        var f = frame
        f.size.width = min(f.width, bounds.width)
        f.size.height = min(f.height, bounds.height)
        f.origin.x = min(max(f.minX, bounds.minX), bounds.maxX - f.width)
        f.origin.y = min(max(f.minY, bounds.minY), bounds.maxY - f.height)
        return f
    }

    static func distance(_ screen: CGRect, _ frame: CGRect) -> CGFloat {
        let dx = max(screen.minX - frame.maxX, frame.minX - screen.maxX, 0)
        let dy = max(screen.minY - frame.maxY, frame.minY - screen.maxY, 0)
        return dx * dx + dy * dy
    }
}

// MARK: - Provider key check

public enum TranslationProviderCheck {
    /// Inline message for the Settings "Test" button. Never throws.
    public static func message(for error: Error) -> String {
        if let e = error as? TranslationProviderError {
            switch e {
            case .http(let status):
                if status == 401 || status == 403 { return "The provider rejected this API key (HTTP \(status))." }
                if status == 404 { return "Not found (HTTP 404). Check the base URL and model." }
                if status == 429 { return "The provider is rate limiting this key (HTTP 429). Try again later." }
                return "The provider returned HTTP \(status)."
            case .badResponse(let why):
                return why == "timeout" ? "The provider did not answer within \(Int(TranslationProviderAPI.timeout)) seconds." : "Unexpected response from the provider."
            case .countMismatch:
                return "The provider answered in an unexpected format."
            }
        }
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "The provider did not answer within \(Int(TranslationProviderAPI.timeout)) seconds."
            case .notConnectedToInternet, .networkConnectionLost: return "No network connection."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "Could not reach the provider. Check the base URL."
            case .secureConnectionFailed, .serverCertificateUntrusted: return "Secure connection to the provider failed."
            default: return "Network error: \(e.localizedDescription)"
            }
        }
        return "Could not test the provider."
    }

    public static let success = "Connected. The key and model work."
    public static let missingKey = "Enter an API key first."
}
