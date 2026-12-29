import AppKit
import ClipdeckCore
import Foundation
import ImageIO
import ApplicationServices
import UniformTypeIdentifiers

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: DatabaseStore!
    private let pruneQueue = DispatchQueue(label: "io.clipdeck.prune", qos: .utility)
    private var pruneTimer: Timer?
    private var monitor: ClipboardMonitor!
    private var drawer: DrawerPanelController!
    private var pasteQueueController: PasteQueuePanelController!
    private var onboardingController: OnboardingWindowController?
    private let timedPause = TimedPauseController()
    private var pauseCheckTimer: Timer?
    private var settingsController: SettingsWindowController?
#if DEBUG
    private var auditRetainedWindows: [Any] = []
#endif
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

        pasteQueueController = PasteQueuePanelController()
        pasteQueueController.onPasteClip = { [weak self] item, plain in
            self?.drawer.pasteSingleFromQueue(item, plainText: plain)
        }
        pasteQueueController.onPasteAll = { [weak self] items, plain in
            self?.drawer.pasteBulkFromQueue(items, plainText: plain)
        }
        drawer.onResizeHeight = { [weak self] height in
            guard let self else { return }
            self.settings.drawerHeight = height
            self.settings.save()
        }
        drawer.onAddToPasteQueue = { [weak self] items in
            self?.pasteQueueController.enqueueFromDrawerAndShow(items)
        }
        monitor.onClipCaptured = { [weak self] item in
            self?.pasteQueueController.enqueueCaptured(item, privacyAllowed: true)
        }
        HotkeyManager.shared.onPasteQueue = { [weak self] in
            guard let self else { return }
            if self.pasteQueueController.isVisible { self.pasteQueueController.stopAndHide() }
            else { self.pasteQueueController.startAndShow() }
        }
        _ = HotkeyManager.shared.updatePasteQueueHotkey(settings.pasteQueueShortcut)
        monitor.onClipsChanged = { [weak self] in
            guard let self, self.drawer.isVisible else { return }
            self.drawer.reloadData()
        }
        timedPause.onStateChanged = { [weak self] paused in
            guard let self else { return }
            self.monitor.isPaused = paused
            self.updateStatusIconForPause(paused)
        }
        pauseCheckTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.timedPause.checkExpiration()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.timedPause.checkExpiration()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.drawer.lockedSession.lockAll()
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer.lockedSession.lockAll()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let win = note.object as? NSWindow else { return }
            win.sharingType = self.settings.hideDuringScreenSharing ? .none : .readOnly
        }
        applyScreenSharingPrivacy()
        monitor.start()
        pruneHistory()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            self?.pruneHistory()
        }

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
        NotificationCenter.default.addObserver(forName: Notification.Name("io.clipdeck.suppressNextCapture"), object: nil, queue: .main) { [weak self] _ in self?.monitor?.suppressNextCapture() }
        registerDistributedCommands()
#if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--audit-isolated") {
            monitor.stop()
            HotkeyManager.shared.unregister()
            if let idx = args.firstIndex(of: "--audit-appearance"), idx + 1 < args.count {
                let mode = args[idx + 1].lowercased()
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                if args.contains("--audit-open-backdrop"), let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main) {
                    let bg = NSWindow(contentRect: screen.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
                    bg.level = .normal
                    bg.isOpaque = true
                    let view = NSView(frame: NSRect(origin: .zero, size: screen.visibleFrame.size))
                    view.wantsLayer = true
                    let grad = CAGradientLayer()
                    grad.frame = view.bounds
                    grad.colors = [
                        NSColor(calibratedRed: 0.98, green: 0.36, blue: 0.42, alpha: 1).cgColor,
                        NSColor(calibratedRed: 0.20, green: 0.56, blue: 0.98, alpha: 1).cgColor,
                        NSColor(calibratedRed: 0.22, green: 0.82, blue: 0.58, alpha: 1).cgColor,
                        NSColor(calibratedRed: 0.96, green: 0.68, blue: 0.16, alpha: 1).cgColor,
                    ]
                    grad.startPoint = CGPoint(x: 0, y: 0)
                    grad.endPoint = CGPoint(x: 1, y: 1)
                    view.layer?.addSublayer(grad)
                    bg.contentView = view
                    bg.orderFront(nil)
                    self.auditRetainedWindows.append(bg)
                }
                if let idx = args.firstIndex(of: "--audit-open-settings") {
                    let section = (idx + 1 < args.count && !args[idx + 1].hasPrefix("--")) ? args[idx + 1] : "general"
                    self.openSettings()
                    self.settingsController?.selectSection(section)
                }
                if args.contains("--audit-open-onboarding") {
                    let ob = OnboardingWindowController(onComplete: { _, _ in })
                    ob.showWindow(nil)
                    ob.window?.orderFrontRegardless()
                    self.auditRetainedWindows.append(ob)
                }
                if args.contains("--audit-open-translate") {
                    let hud = TranslationHUD()
                    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
                    let center = NSPoint(x: screen.midX, y: screen.midY)
                    hud.showCard(
                        TranslationHUD.CardContent(
                            original: "macOS 27 Liquid Glass uses real optical refraction and concentric geometry.",
                            translated: "macOS 27 液態玻璃採用真實光學折射與同心圓角幾何。",
                            source: "English",
                            target: "繁體中文",
                            note: "On-device Apple Translation",
                            canReplace: true,
                            canSwap: true,
                            translatedLines: nil,
                            translatedBodies: nil
                        ),
                        selection: nil,
                        mouse: center
                    )
                    self.auditRetainedWindows.append(hud)
                }
                if args.contains("--audit-open-queue") {
                    self.togglePasteQueue()
                }
                if args.contains("--audit-open-editor") {
                    self.drawer.auditOpenEditor(mode: "text")
                }
                if args.contains("--audit-open-color-editor") {
                    self.drawer.auditOpenEditor(mode: "color")
                }
                if args.contains("--audit-open-drawer") {
                    self.drawer.show()
                }
                if args.contains("--audit-multi-select") {
                    self.drawer.auditSelectFirstCards(2)
                }
                if let idx = args.firstIndex(of: "--audit-hover-index"), idx + 1 < args.count, let hi = Int(args[idx + 1]) {
                    self.drawer.auditHoverCard(at: hi)
                }
                if args.contains("--audit-open-preview") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        self?.drawer.togglePreviewForSelected()
                    }
                }
            }
        }
#endif
    }

    /// Opening Clipdeck again from Finder or Spotlight shows the drawer, which matters when the menu bar icon is hidden.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        drawer?.show()
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        pruneTimer?.invalidate()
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
            if monitor.isPaused {
                menu.addItem(withTitle: "Resume Capture", action: #selector(resumeCapture), keyEquivalent: "")
            } else {
                let pauseRoot = NSMenuItem(title: "Pause Capture", action: nil, keyEquivalent: "")
                let pauseSub = NSMenu()
                pauseSub.addItem(withTitle: "5 Minutes", action: #selector(pauseFor5Min), keyEquivalent: "")
                pauseSub.addItem(withTitle: "15 Minutes", action: #selector(pauseFor15Min), keyEquivalent: "")
                pauseSub.addItem(withTitle: "1 Hour", action: #selector(pauseFor1Hour), keyEquivalent: "")
                pauseSub.addItem(.separator())
                pauseSub.addItem(withTitle: "Until Resumed", action: #selector(pauseIndefinitely), keyEquivalent: "")
                pauseRoot.submenu = pauseSub
                menu.addItem(pauseRoot)
            }
            menu.addItem(withTitle: menuTitle("Start Paste Queue", shortcut: settings.pasteQueueShortcut), action: #selector(togglePasteQueue), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: menuTitle("Capture Region", shortcut: settings.screenshot.regionCapture), action: #selector(captureRegion), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Capture Window", shortcut: settings.screenshot.windowCapture), action: #selector(captureWindow), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Scrolling Capture", shortcut: settings.screenshot.scrollingCapture), action: #selector(captureScrolling), keyEquivalent: "")
            menu.addItem(withTitle: menuTitle("Capture OCR Text", shortcut: settings.screenshot.ocrCapture), action: #selector(captureOCR), keyEquivalent: "")
            menu.addItem(withTitle: "New Code Shot", action: #selector(newCodeShot), keyEquivalent: "")
            menu.addItem(.separator())
            let diagTitle = DiagnosticsLogger.shared.isRecording ? "Stop and Copy Diagnostics" : "Start Diagnostics"
            menu.addItem(withTitle: diagTitle, action: #selector(toggleDiagnostics), keyEquivalent: "")
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesManual), keyEquivalent: "")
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
        if monitor.isPaused { timedPause.resume() } else { timedPause.pause(for: .indefinite) }
    }

    @objc private func togglePasteQueue() {
        if pasteQueueController.isVisible { pasteQueueController.stopAndHide() } else { pasteQueueController.startAndShow() }
    }

    @objc private func showOnboarding() {
        if onboardingController == nil {
            onboardingController = OnboardingWindowController(currentShortcut: settings.drawerShortcut, currentRetention: settings.retentionPolicy) { [weak self] shortcut, retention in
                guard let self else { return }
                self.settings.drawerShortcut = shortcut
                self.settings.retentionPolicy = retention
                self.settings.save()
                _ = HotkeyManager.shared.updateDrawerHotkey(shortcut)
            }
        }
        onboardingController?.refreshPermissions()
        onboardingController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    
    @objc private func toggleDiagnostics() {
        if DiagnosticsLogger.shared.isRecording {
            let report = DiagnosticsLogger.shared.stopAndExport()
            monitor?.suppressNextCapture()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            FloatingToast.show("Diagnostics copied (clipboard content excluded)")
        } else {
            DiagnosticsLogger.shared.start()
            DiagnosticsLogger.shared.record(event: "menu.diagnostics_started", code: "OK")
            FloatingToast.show("Diagnostics recording started")
        }
    }

    @objc private func checkForUpdatesManual() {
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let checker = UpdateChecker()
        Task { @MainActor in
            let outcome = await checker.check(currentVersion: current, manual: true)
            let alert = NSAlert()
            switch outcome {
            case .upToDate(let v):
                alert.messageText = "Clipdeck is Up to Date"
                alert.informativeText = "Version \(v) is the latest available release."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            case .available(let latest, let urlStr, let notes):
                alert.messageText = "Update Available (\(latest))"
                alert.informativeText = (notes?.isEmpty == false ? notes! : "A new Clipdeck release is available on GitHub.") + "\n\nOpen the release page to review and download?"
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn, let u = URL(string: urlStr) {
                    NSWorkspace.shared.open(u)
                }
            case .failed(let msg, _):
                alert.alertStyle = .warning
                alert.messageText = "Update Check Failed"
                alert.informativeText = msg
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(settings: settings) { [weak self] updated in
                self?.settings = updated
                self?.statusItem.isVisible = !updated.hideMenuBarIcon
                HotkeyManager.shared.updateScreenshotHotkeys(updated.screenshot)
                self?.pruneHistory()
                if self?.drawer.isVisible == true {
                    self?.drawer.reloadData()
                }
            }
            settingsController?.pruningCountProvider = { [weak self] policy, limit in
                (try? self?.store.countEligibleForPruning(policy: policy, countLimit: limit)) ?? 0
            }
            settingsController?.onExportBackup = { [weak self] in self?.exportBackup() }
            settingsController?.onImportBackup = { [weak self] in self?.importBackup() }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func clearUnpinned() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear unpinned clipboard history?"
        alert.informativeText = "Pinned items in your pinboards will be kept. This cannot be undone."
        alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? store.clearUnpinned()
        drawer.reloadData()
    }

    /// Applies the retention policy off the main thread and refreshes an open drawer when clips were removed.
    private func pruneHistory() {
        guard let store else { return }
        let settings = self.settings
        pruneQueue.async { [weak self] in
            do {
                let removed = try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
                guard removed > 0 else { return }
                DispatchQueue.main.async {
                    guard let self, self.drawer.isVisible else { return }
                    self.drawer.reloadData()
                }
            } catch {
                NSLog("Clipdeck could not prune history: %@", error.localizedDescription)
            }
        }
    }

    // MARK: - Backup

    private static let backupContentType = UTType(filenameExtension: ClipdeckBackup.fileExtension) ?? .data

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.backupContentType]
        panel.nameFieldStringValue = "Clipdeck Backup.\(ClipdeckBackup.fileExtension)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let password = promptPassword(
            message: "Protect the backup with a password?",
            informative: "Leave empty to save without encryption. A forgotten password cannot be recovered.",
            button: "Export"
        ) else { return }
        guard let store else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let summary = try ClipdeckBackup.exportArchive(from: store, to: url, password: password)
                FloatingToast.show("Exported \(summary.clipsCount) clips, \(summary.pinboardsCount) pinboards and \(summary.mediaFilesCount) media files" + (summary.encrypted ? " (encrypted)" : ""))
            } catch {
                FloatingToast.show("Could not export backup: \(error.localizedDescription)")
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.backupContentType]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let password: String?
        do {
            if try ClipdeckBackup.isEncryptedArchive(at: url) {
                guard let entered = promptPassword(message: "Enter the backup password", informative: "This backup is encrypted.", button: "Import") else { return }
                password = entered
            } else {
                password = nil
            }
        } catch {
            FloatingToast.show("Could not import backup: \(error.localizedDescription)")
            return
        }
        guard let store else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let summary = try ClipdeckBackup.importArchive(from: url, into: store, password: password)
                DispatchQueue.main.async {
                    self?.drawer.reloadData()
                    FloatingToast.show("Imported \(summary.clipsCount) clips, \(summary.pinboardsCount) new pinboards and \(summary.mediaFilesCount) media files")
                }
            } catch {
                FloatingToast.show("Could not import backup: \(error.localizedDescription)")
            }
        }
    }

    /// Returns the entered password (possibly empty), or nil when cancelled.
    private func promptPassword(message: String, informative: String, button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informative
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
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
        monitor?.suppressNextCapture()
        do { _ = try importer().importImageData(data, title: title, pinboardID: nil, sourceName: "Clipdeck", forceNew: false); try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit); if drawer.isVisible { drawer.reloadData() } }
        catch { NSLog("Clipdeck could not save screenshot: %@", error.localizedDescription); FloatingToast.show("Could not save screenshot to history") }
    }
    private func copyOCR(_ text: String) {
        monitor?.suppressNextCapture()
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        do { _ = try importer().importText(text, pinboardID: nil, sourceName: "Clipdeck"); try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit); if drawer.isVisible { drawer.reloadData() } }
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

    private func applyScreenSharingPrivacy() {
        let hidden = settings.hideDuringScreenSharing
        for window in NSApp.windows {
            window.sharingType = hidden ? .none : .readOnly
        }
        pasteQueueController?.setSharingHidden(hidden)
    }

    private func updateStatusIconForPause(_ paused: Bool) {
        guard let button = statusItem?.button else { return }
        button.appearsDisabled = paused
        button.toolTip = paused ? "Clipdeck (Paused)" : "Clipdeck"
    }

    @objc private func pauseFor5Min() { timedPause.pause(for: .minutes5); FloatingToast.show("Paused clipboard for 5 minutes") }
    @objc private func pauseFor15Min() { timedPause.pause(for: .minutes15); FloatingToast.show("Paused clipboard for 15 minutes") }
    @objc private func pauseFor1Hour() { timedPause.pause(for: .hour1); FloatingToast.show("Paused clipboard for 1 hour") }
    @objc private func pauseIndefinitely() { timedPause.pause(for: .indefinite); FloatingToast.show("Paused clipboard until resumed") }
    @objc private func resumeCapture() { timedPause.resume(); FloatingToast.show("Clipboard capture resumed") }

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
        center.addObserver(forName: Notification.Name("io.clipdeck.showPasteQueue"), object: nil, queue: .main) { [weak self] _ in
            self?.pasteQueueController.startAndShow()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.dismissPasteQueue"), object: nil, queue: .main) { [weak self] _ in
            self?.pasteQueueController.stopAndHide()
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
        center.addObserver(forName: Notification.Name("io.clipdeck.showOnboarding"), object: nil, queue: .main) { [weak self] _ in
            self?.showOnboarding()
        }
        
        #if DEBUG
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.closeAll"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.drawer?.auditCloseAll()
            self.pasteQueueController?.stopAndHide()
            self.settingsController?.close()
            self.onboardingController?.close()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.onboarding"), object: nil, queue: .main) { [weak self] _ in
            self?.showOnboarding()
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.multiSelect"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer?.show()
            self?.drawer?.auditSelectFirstCards(3)
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.searchFilter"), object: nil, queue: .main) { [weak self] note in
            let q = (note.userInfo?["query"] as? String) ?? "http"
            self?.drawer?.show()
            self?.drawer?.auditApplyCombinedFilter(kind: .link, query: q)
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.pasteQueuePopulated"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.pasteQueueController == nil { self.togglePasteQueue() }
            if let q = self.pasteQueueController {
                q.queue.stop(); q.queue.start()
                q.queue.enqueueFromDrawer([
                    ClipItem(kind: .text, contentHash: "q1", textContent: "First queued item — release notes summary", title: "Release notes summary"),
                    ClipItem(kind: .link, contentHash: "q2", textContent: "https://github.com/needleapdo0610/clipdeck", title: "github.com/needleapdo0610/clipdeck", urlHost: "github.com"),
                    ClipItem(kind: .code, contentHash: "q3", textContent: "swift test --disable-sandbox", title: "swift test --disable-sandbox", codeLanguage: "bash")
                ])
                q.startAndShow()
            }
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.suggestions"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer?.show()
            self?.drawer?.toggleContextSuggestions(overrideContext: ActiveWindowContext(appBundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: "Clipdeck — SwiftUI Liquid Glass"))
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.drawerHeight"), object: nil, queue: .main) { [weak self] note in
            let h = (note.userInfo?["height"] as? NSNumber)?.doubleValue ?? 220
            self?.drawer?.show()
            self?.drawer?.auditSetDrawerHeight(CGFloat(h))
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.editor"), object: nil, queue: .main) { [weak self] note in
            let mode = (note.userInfo?["mode"] as? String) ?? "text"
            self?.drawer?.auditOpenEditor(mode: mode)
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.pdfPreview"), object: nil, queue: .main) { [weak self] note in
            if let path = note.userInfo?["path"] as? String {
                self?.drawer?.auditOpenPDFPreview(url: URL(fileURLWithPath: path))
            }
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.webPreview"), object: nil, queue: .main) { [weak self] _ in
            self?.drawer?.auditOpenWebPreview(urlString: "https://example.com")
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.settingsSection"), object: nil, queue: .main) { [weak self] note in
            self?.openSettings()
            let sec = (note.userInfo?["section"] as? String) ?? "top"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self?.settingsController?.scrollToSection(sec)
            }
        }
        center.addObserver(forName: Notification.Name("io.clipdeck.audit.updateAlert"), object: nil, queue: .main) { _ in
            let alert = NSAlert()
            alert.messageText = "Update Available (v2.0.0)"
            alert.informativeText = "Mocked release feed preview: Clipdeck v2.0.0 is available on GitHub." + "\n\n" + "Open the release page to review and download?"
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "Later")
            let win = alert.window
            win.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                win.close()
            }
        }

        #endif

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
