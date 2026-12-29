import Carbon
import ClipdeckCore
import Foundation

public final class HotkeyManager {
    public static let shared = HotkeyManager()
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    public var onCapture: ((UInt32) -> Void)?
    private var suspended = false
    private var lastSettings = ScreenshotSettings()
    private var onToggle: (() -> Void)?
    public var onPasteQueue: (() -> Void)?
    private var pasteQueueShortcut = ClipdeckSettings.defaultPasteQueueShortcut
    private var translation = TranslationSettings.load()
    private var drawerShortcut = ClipdeckSettings.defaultDrawerShortcut
    private init() {}
    /// Returns false when the opening shortcut is enabled but could not be registered.
    @discardableResult
    public func registerDefaultHotkey(_ shortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut, onToggle: @escaping () -> Void) -> Bool {
        drawerShortcut = shortcut
        self.onToggle = onToggle
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
                guard let event, let data else { return noErr }
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == OSType(0x434C5044) else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(data).takeUnretainedValue()
                DispatchQueue.main.async { if id.id == 1 { manager.onToggle?() } else if id.id == 9 { manager.onPasteQueue?() } else { manager.onCapture?(id.id) } }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        _ = registerPasteQueueHotkey()
        return suspended || registerDrawerHotkey()
    }
    /// Stores and registers the global shortcut that opens the drawer. Returns false only when registration failed;
    /// a cleared shortcut, or one stored while hotkeys are suspended, counts as success.
    @discardableResult
    public func updateDrawerHotkey(_ shortcut: CaptureShortcut) -> Bool {
        drawerShortcut = shortcut
        guard !suspended, onToggle != nil else { return true }
        return registerDrawerHotkey()
    }
    @discardableResult
    private func registerDrawerHotkey() -> Bool {
        if let old = refs.removeValue(forKey: 1) { UnregisterEventHotKey(old) }
        guard drawerShortcut.enabled else { return true }
        return register(id: 1, key: drawerShortcut.keyCode, modifiers: drawerShortcut.modifiers)
    }
    @discardableResult
    private func register(id: UInt32, key: UInt32, modifiers: UInt32) -> Bool {
        if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: OSType(0x434C5044), id: id), GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs[id] = ref; return true }
        NSLog("Clipdeck could not register hotkey %u (%d)", id, status)
        return false
    }
    public func setSuspended(_ suspended: Bool) {
        guard self.suspended != suspended else { return }; self.suspended = suspended
        if suspended { refs.values.forEach { UnregisterEventHotKey($0) }; refs.removeAll() }
        else { if onToggle != nil { registerDrawerHotkey() }; updateScreenshotHotkeys(lastSettings) }
    }
    public func updateScreenshotHotkeys(_ config: ScreenshotSettings) {
        lastSettings = config
        guard !suspended else { return }
        if let old = refs.removeValue(forKey: 6) { UnregisterEventHotKey(old) }
        for (id, shortcut) in [(UInt32(2), config.regionCapture), (3, config.windowCapture), (4, config.scrollingCapture), (5, config.ocrCapture)] {
            if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
            if shortcut.enabled { register(id: id, key: shortcut.keyCode, modifiers: shortcut.modifiers) }
        }
        registerTranslationHotkey()
        if CodeShotHotkey.conflicts(settings: config) { NSLog("Clipdeck Code Shot hotkey conflicts with another shortcut") }
        else { register(id: 6, key: 46, modifiers: 768) }
    }
    public func updateTranslationHotkey() {
        translation = TranslationSettings.load()
        guard !suspended else { return }
        registerTranslationHotkey()
    }
    private func registerTranslationHotkey() {
        if let old = refs.removeValue(forKey: 7) { UnregisterEventHotKey(old) }
        if let old = refs.removeValue(forKey: 8) { UnregisterEventHotKey(old) }
        guard translation.shortcut.enabled else { return }
        if TranslationShortcut.conflicts(translation: translation, screenshots: lastSettings, drawerShortcut: drawerShortcut) { NSLog("Clipdeck translation hotkey conflicts with another shortcut"); return }
        register(id: 7, key: translation.shortcut.keyCode, modifiers: translation.shortcut.modifiers)
        registerPreviewHotkey()
    }
    /// Option added to the translation shortcut always shows the translation card (id 8).
    private func registerPreviewHotkey() {
        if let old = refs.removeValue(forKey: 8) { UnregisterEventHotKey(old) }
        guard translation.shortcut.enabled else { return }
        let option = UInt32(Carbon.optionKey)
        guard translation.shortcut.modifiers & option == 0 else { return }
        register(id: 8, key: translation.shortcut.keyCode, modifiers: translation.shortcut.modifiers | option)
    }
    @discardableResult
    public func updatePasteQueueHotkey(_ shortcut: CaptureShortcut) -> Bool {
        pasteQueueShortcut = shortcut
        guard !suspended else { return true }
        return registerPasteQueueHotkey()
    }
    @discardableResult
    private func registerPasteQueueHotkey() -> Bool {
        if let old = refs.removeValue(forKey: 9) { UnregisterEventHotKey(old) }
        guard pasteQueueShortcut.enabled else { return true }
        return register(id: 9, key: pasteQueueShortcut.keyCode, modifiers: pasteQueueShortcut.modifiers)
    }
    public func unregister() { refs.values.forEach { UnregisterEventHotKey($0) }; refs.removeAll(); if let handler { RemoveEventHandler(handler); self.handler = nil } }
}
