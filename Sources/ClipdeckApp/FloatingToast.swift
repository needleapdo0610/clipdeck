import AppKit

public enum FloatingToast {
    private static var panels: [NSPanel] = []
    public static func show(_ message: String) {
        DispatchQueue.main.async {
            let label = NSTextField(labelWithString: message)
            label.font = NordTheme.sansFont(size: 13, weight: .medium)
            label.textColor = NordTheme.primaryText
            label.sizeToFit()
            let size = NSSize(width: label.frame.width + 32, height: 38)
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let frame = screen?.visibleFrame ?? .zero
            let panel = NSPanel(contentRect: NSRect(x: frame.midX-size.width/2, y: frame.minY+80, width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
            panel.ignoresMouseEvents = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = NSView(frame: NSRect(origin: .zero, size: size)); view.wantsLayer = true
            view.appearance = NSAppearance(named: .darkAqua)
            view.layer?.backgroundColor = NSColor(calibratedRed: 0.18, green: 0.20, blue: 0.25, alpha: 0.97).cgColor
            view.layer?.cornerRadius = 19
            label.frame.origin = NSPoint(x: 16, y: (size.height-label.frame.height)/2)
            view.addSubview(label); panel.contentView = view; panels.append(panel); panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                NSAnimationContext.runAnimationGroup { context in context.duration = 0.25; panel.animator().alphaValue = 0 } completionHandler: {
                    panel.orderOut(nil); panels.removeAll { $0 === panel }
                }
            }
        }
    }
}
