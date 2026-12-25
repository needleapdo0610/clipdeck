import AppKit
import ClipdeckCore
import Foundation

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: DatabaseStore!
    private var monitor: ClipboardMonitor!
    private var drawer: DrawerPanelController!
    private var settingsController: SettingsWindowController?
    private var settings = ClipdeckSettings.load()
    private var statusItem: NSStatusItem!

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

        do {
            store = try DatabaseStore()
        } catch {
            NSLog("Clipdeck failed to open database: %@", error.localizedDescription)
            NSApp.terminate(nil)
            return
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

        setupStatusItem()
        HotkeyManager.shared.registerDefaultHotkey { [weak self] in
            self?.drawer.toggle()
        }
        registerDistributedCommands()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
        HotkeyManager.shared.unregister()
    }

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
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Toggle Clipdeck (⇧⌘V)", action: #selector(toggleDrawer), keyEquivalent: "")
            let pauseTitle = monitor.isPaused ? "Resume Capture" : "Pause Capture"
            menu.addItem(withTitle: pauseTitle, action: #selector(togglePause), keyEquivalent: "")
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
