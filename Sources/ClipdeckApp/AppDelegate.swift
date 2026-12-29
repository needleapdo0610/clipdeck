import AppKit
import ClipdeckCore
import Foundation
import ImageIO
import ApplicationServices

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: DatabaseStore!
    private var monitor: ClipboardMonitor!
    private var drawer: DrawerPanelController!
    private var settingsController: SettingsWindowController?
    private var settings = ClipdeckSettings.load()
    private var captureManager: ScreenshotCaptureManager!
    private var statusItem: NSStatusItem!
    private var translator: SelectionTranslator!

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                DistributedNotificationCenter.default().postNotificationName(
                    Notification.Name("io.clipdeck.toggleDrawer"),
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)
        installEditMenu()

        do {
            store = try DatabaseStore()
        } catch {
            NSLog("Clipdeck failed to open database: %@", error.localizedDescription)
            NSApp.terminate(nil)
            return
        }

        if let warning = store.labelMigrationWarning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { FloatingToast.show(warning) }
        }

        monitor = ClipboardMonitor(store: store, settingsProvider: { [weak self] in
            self?.settings ?? ClipdeckSettings()
        })

        drawer = DrawerPanelController(
            store: store,
            monitor: monitor,
            settingsProvider: { [weak self] in self?.settings ?? ClipdeckSettings() },
            onOpenSettings: { [weak self] in self?.openSettings() }
        )

        monitor.onClipsChanged = { [weak self] in
            guard let self, self.drawer.isVisible else { return }
            self.drawer.reloadData()
        }
        monitor.start()

        captureManager = ScreenshotCaptureManager(settings: { [weak self] in self?.settings.screenshot ?? ScreenshotSettings() }, saveClip: { [weak self] data, title in self?.saveImage(data, title: title) }, copyText: { [weak self] text in self?.copyOCR(text) })
        drawer.onCapture = { [weak self] id in self?.capture(id) }
        captureManager.onWillOpenEditor = { [weak self] in self?.drawer.dismiss(animated: false) }
        drawer.onEditImage = { [weak self] item in self?.openAnnotationEditor(for: item) }
        drawer.onOCRImage = { [weak self] item in self?.runOCROnItem(item) }
        translator = SelectionTranslator(monitor: monitor)
        MainActor.assumeIsolated { translator.prewarm() }
        setupStatusItem()
        let drawerHotkeyRegistered = HotkeyManager.shared.registerDefaultHotkey(settings.drawerShortcut) { [weak self] in
            self?.drawer.handleActivationShortcut()
        }
        // A hidden icon plus an unusable shortcut would leave no way in, so keep the icon for this session.
        if !drawerHotkeyRegistered { statusItem.isVisible = true }
        HotkeyManager.shared.onCapture = { [weak self] id in self?.capture(id) }
        HotkeyManager.shared.updateScreenshotHotkeys(settings.screenshot)
        registerDistributedCommands()
    }

    /// Opening Clipdeck again from Finder or Spotlight shows the drawer, which matters when the menu bar icon is hidden.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        drawer?.show()
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
        HotkeyManager.shared.unregister()
    }

    private func menuTitle(_ title: String, shortcut: CaptureShortcut) -> String { shortcut.enabled && !shortcut.displayString.isEmpty ? "\(title) (\(shortcut.displayString))" : title }
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            let img = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "Clipdeck")?.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            btn.image = img
            btn.action = #selector(statusItemClicked(_:))
            btn.target = self
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.isVisible = !settings.hideMenuBarIcon
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if MenuBarClickRouter.shouldShowMenu(isRightClick: event?.type == .rightMouseUp, controlPressed: event?.modifierFlags.contains(.control) == true) {
            let menu = NSMenu()
            menu.addItem(withTitle: menuTitle("Toggle Clipdeck", shortcut: settings.drawerShortcut), action: #selector(toggleDrawer), keyEquivalent: "")
            let pauseTitle = monitor.isPaused ? "Resume Capture" : "Pause Capture"
            menu.addItem(withTitle: pauseTitle, action: #selector(togglePause), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: menuTitle("Capture Region", shortcut: settings.screenshot.regionCapture), action: #selector(captureRegion), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Capture Window", shortcut: settings.screenshot.windowCapture), action: #selector(captureWindow), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Scrolling Capture", shortcut: settings.screenshot.scrollingCapture), action: #selector(captureScrolling), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Capture OCR Text", shortcut: settings.screenshot.ocrCapture), action: #selector(captureOCR), keyEquivalent: "")
            menu.addItem(withTitle: "New Code Shot", action: #selector(newCodeShot), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
            menu.addItem(withTitle: "Clear Unpinned History", action: #selector(clearUnpinned), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Clipdeck", action: #selector(quitApp), keyEquivalent: "q")
            for item in menu.items { item.target = self }
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            drawer.toggle()
        }
    }

    @objc private func toggleDrawer() { drawer.toggle() }

    @objc private func togglePause() {
        monitor.isPaused.toggle()
    }

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(settings: settings) { [weak self] updated in
                self?.settings = updated
                self?.statusItem.isVisible = !updated.hideMenuBarIcon
                HotkeyManager.shared.updateScreenshotHotkeys(updated.screenshot)
                try? self?.store.pruneToLimit(updated.historyLimit)
                if self?.drawer.isVisible == true {
                    self?.drawer.reloadData()
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func clearUnpinned() {
        try? store.clearUnpinned()
        drawer.reloadData()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func newCodeShot() {
        drawer.dismiss(animated: false)
        CodeShotWindowController.show(saveClip: { [weak self] data, title in self?.saveImage(data, title: title) }, editImage: { [weak self] image in self?.captureManager.openEditor(image: image, title: "Code Shot") })
    }
    private func codeShotFromSelection() {
        // Read before Clipdeck activates, while the app holding the selection is still frontmost.
        let frontmost = NSWorkspace.shared.frontmostApplication
        let sourceApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost?.localizedName
        var focused: CFTypeRef?
        var selected: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        var axText: String?
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
           AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success {
            axText = selected as? String
        }
        switch SelectionCapture.resolve(axText: axText, trusted: AXIsProcessTrusted(), pasteboard: SelectionClipboard(monitor: monitor)) {
        case .text(let text):
            drawer.dismiss(animated: false)
            CodeShotWindowController.show(initialText: text, sourceApp: sourceApp, saveClip: { [weak self] data, title in self?.saveImage(data, title: title) }, editImage: { [weak self] image in self?.captureManager.openEditor(image: image, title: "Code Shot") })
        case .needsAccessibility: FloatingToast.show("Clipdeck needs Accessibility access to read the selection. Enable it in System Settings > Privacy & Security > Accessibility.")
        case .none: FloatingToast.show("No text selected")
        }
    }
    @objc private func captureRegion() { capture(2) }
    @objc private func captureWindow() { capture(3) }
    @objc private func captureScrolling() { capture(4) }
    @objc private func captureOCR() { capture(5) }
    private func capture(_ id: UInt32) {
        if id == 6 { codeShotFromSelection(); return }
        if id == 7 || id == 8 {
            MainActor.assumeIsolated { translator.translateSelection(forceCard: id == 8) }
            return
        }
        // Keep an open drawer on screen so it is part of the frozen frame and can be captured.
        DispatchQueue.main.async { [weak self] in
            guard let manager = self?.captureManager else { return }
            switch id { case 2: manager.captureRegion(); case 3: manager.captureWindow(); case 4: manager.captureScrolling(); case 5: manager.captureOCR(); default: break }
        }
    }
    private func importer() -> ClipImporter {
        ClipImporter(store: store, mediaDirectory: ClipdeckPaths.mediaDirectory, thumbnail: { ClipboardMonitor.makeThumbnailPNG(fromData: $0, maxDimension: 480) })
    }
    private func saveImage(_ data: Data, title: String) {
        do { _ = try importer().importImageData(data, title: title, pinboardID: nil, sourceName: "Clipdeck", forceNew: true); try store.pruneToLimit(settings.historyLimit); if drawer.isVisible { drawer.reloadData() } }
        catch { NSLog("Clipdeck could not save screenshot: %@", error.localizedDescription); FloatingToast.show("Could not save screenshot to history") }
    }
    private func copyOCR(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        do { _ = try importer().importText(text, pinboardID: nil, sourceName: "Clipdeck"); try store.pruneToLimit(settings.historyLimit); if drawer.isVisible { drawer.reloadData() } }
        catch { NSLog("Clipdeck could not save OCR text: %@", error.localizedDescription) }
        FloatingToast.show("Copied text")
    }
    private func openAnnotationEditor(for item: ClipItem) {
        guard let path = item.imagePath, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { FloatingToast.show("Could not open image"); return }
        drawer.dismiss(); captureManager.openEditor(image: image, title: item.title)
    }
    private func runOCROnItem(_ item: ClipItem) {
        guard let path = item.imagePath else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            let text = OCRService().recognizeTextOrQR(in: image)
            DispatchQueue.main.async { guard let self else { return }; if let text, !text.isEmpty { try? self.store.updateOCRText(clipID: item.id, text: text); self.copyOCR(text) } else { FloatingToast.show("No text detected") } }
        }
    }

    private func registerDistributedCommands() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("io.clipdeck.toggleDrawer"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.toggle()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.showDrawer"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.show()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.dismissDrawer"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.dismiss()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.setSearch"), object: nil, queue: .main) { [weak self] note in
            let q = (note.object as? String) ?? ""
            self?.drawer.setSearchQuery(q)
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.toggleTransforms"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.toggleTransformsForSelected()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.togglePreview"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.togglePreviewForSelected()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.openSettings"), object: nil, queue: .main) { [weak self] _ in
            self?.openSettings()
        }
    }
}

private struct SelectionClipboard: SelectionPasteboard {
    let monitor: ClipboardMonitor
    private var board: NSPasteboard { .general }
    func snapshot() -> [[(NSPasteboard.PasteboardType, Data)]] {
        (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }
    func copySelection() -> Bool {
        let count = board.changeCount
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: false) else { return false }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        let deadline = Date().addingTimeInterval(0.6)
        while board.changeCount == count && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        guard board.changeCount != count else { return false }
        monitor.discardCurrentChange()
        return true
    }
    func copiedText() -> String? { board.string(forType: .string) }
    func restore(_ snapshot: [[(NSPasteboard.PasteboardType, Data)]]) {
        board.clearContents()
        let items: [NSPasteboardItem] = snapshot.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { board.writeObjects(items) }
        monitor.discardCurrentChange()
    }
}


extension AppDelegate {
    /// Accessory apps have no menu bar, but key equivalents such as ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z are dispatched
    /// through the main menu, so text fields (for example the API key field) need an Edit menu.
    func installEditMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
