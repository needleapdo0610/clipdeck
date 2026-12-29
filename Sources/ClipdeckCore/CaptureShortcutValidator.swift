import Foundation

public let cmdKey: UInt32 = 256, shiftKey: UInt32 = 512, optionKey: UInt32 = 2048, controlKey: UInt32 = 4096
public let drawerShortcutKeyCode: UInt32 = 9, drawerShortcutModifiers: UInt32 = 768
public enum CaptureShortcutAction: String, CaseIterable, Equatable, Sendable {
    case regionCapture, windowCapture, scrollingCapture, ocrCapture
    public var title: String { switch self { case .regionCapture: return "Region Capture"; case .windowCapture: return "Window Capture"; case .scrollingCapture: return "Scrolling Capture"; case .ocrCapture: return "Quick OCR Capture" } }
}
public extension ScreenshotSettings {
    subscript(action: CaptureShortcutAction) -> CaptureShortcut {
        get { switch action { case .regionCapture: return regionCapture; case .windowCapture: return windowCapture; case .scrollingCapture: return scrollingCapture; case .ocrCapture: return ocrCapture } }
        set { switch action { case .regionCapture: regionCapture = newValue; case .windowCapture: windowCapture = newValue; case .scrollingCapture: scrollingCapture = newValue; case .ocrCapture: ocrCapture = newValue } }
    }
    mutating func resetShortcutsToDefaults() { let defaults = ScreenshotSettings(); for action in CaptureShortcutAction.allCases { self[action] = defaults[action] } }
}
public enum CaptureShortcutFormatter {
    private static let keys: [UInt32: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"␣",50:"`",51:"⌫",117:"⌦",123:"←",124:"→",125:"↓",126:"↑",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",105:"F13",107:"F14",113:"F15",106:"F16",64:"F17",79:"F18",80:"F19",90:"F20"]
    private static let functions: Set<UInt32> = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
    public static func keySymbol(for keyCode: UInt32) -> String? { keys[keyCode] }
    public static func isFunctionKey(_ keyCode: UInt32) -> Bool { functions.contains(keyCode) }
    public static func modifierString(for modifiers: UInt32) -> String { [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")].filter { modifiers & $0.0 != 0 }.map(\.1).joined() }
    public static func displayString(keyCode: UInt32, modifiers: UInt32) -> String? { keySymbol(for: keyCode).map { modifierString(for: modifiers) + $0 } }
}
public enum CaptureShortcutValidationResult: Equatable, Sendable { case valid(CaptureShortcut), invalid(reason: String), conflict(with: String) }
public enum CaptureShortcutValidator {
    public static func validate(keyCode: UInt32, modifiers: UInt32, for action: CaptureShortcutAction, in settings: ScreenshotSettings, drawerShortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut) -> CaptureShortcutValidationResult {
        let mask = modifiers & (cmdKey | shiftKey | optionKey | controlKey)
        guard let formatted = CaptureShortcutFormatter.displayString(keyCode: keyCode, modifiers: mask), keyCode != 53 else { return .invalid(reason: "Unsupported key") }
        guard mask & (cmdKey | optionKey | controlKey) != 0 || CaptureShortcutFormatter.isFunctionKey(keyCode) else { return .invalid(reason: "Include ⌘, ⌥, or ⌃ with a key") }
        if drawerShortcut.matches(keyCode: keyCode, modifiers: mask) { return .conflict(with: "Toggle Clipdeck drawer (\(drawerShortcut.displayString))") }
        for other in CaptureShortcutAction.allCases where other != action { let shortcut = settings[other]; if shortcut.enabled && shortcut.keyCode == keyCode && shortcut.modifiers & (cmdKey | shiftKey | optionKey | controlKey) == mask { return .conflict(with: other.title) } }
        return .valid(CaptureShortcut(keyCode: keyCode, modifiers: mask, displayString: formatted))
    }
}
