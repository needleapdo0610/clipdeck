import AppKit
import ClipdeckCore

/// Small non-activating status capsule shown near the pointer while translating.

final class TranslationHUD {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    func show(_ message: String, spinning: Bool, near point: NSPoint, autoHide: TimeInterval? = nil) {
        hideTask?.cancel()
        label.stringValue = message
        label.font = NordTheme.sansFont(size: 12.5, weight: .medium)
        label.textColor = NordTheme.primaryText
        label.sizeToFit()
        let spinnerWidth: CGFloat = spinning ? 22 : 0
        let size = NSSize(width: label.frame.width + 28 + spinnerWidth, height: 34)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: point.x + 14, y: point.y - size.height - 18)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        let view = panel.contentView!
        view.frame = NSRect(origin: .zero, size: size)
        spinner.frame = NSRect(x: 12, y: 9, width: 16, height: 16)
        spinner.isHidden = !spinning
        if spinning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        label.frame.origin = NSPoint(x: 14 + spinnerWidth, y: (size.height - label.frame.height) / 2)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if let autoHide {
            hideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(autoHide * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
    }

    func hide() {
        hideTask?.cancel()
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(calibratedRed: 0.18, green: 0.20, blue: 0.25, alpha: 0.97).cgColor
        view.layer?.cornerRadius = 17
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NordTheme.outerBorder.cgColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        view.addSubview(spinner)
        view.addSubview(label)
        panel.contentView = view
        return panel
    }
}
