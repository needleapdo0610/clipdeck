import AppKit

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() }
        else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c", let image = (contentView as? PinView)?.image {
            NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]); FloatingToast.show("Copied")
        } else { super.keyDown(with: event) }
    }
    override func scrollWheel(with event: NSEvent) { alphaValue = min(1, max(0.25, alphaValue + event.scrollingDeltaY * 0.01)) }
}
private final class PinView: NSImageView {
    private let closeButton = NSButton(title: "×", target: nil, action: nil)
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { window?.close() } else { super.mouseDown(with: event) } }
    override func updateTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }
    func configure() {
        wantsLayer = true; layer?.cornerRadius = 10; layer?.masksToBounds = true
        imageScaling = .scaleProportionallyUpOrDown
        closeButton.frame = NSRect(x: 8, y: bounds.height-30, width: 24, height: 24)
        closeButton.autoresizingMask = [.minYMargin]; closeButton.bezelStyle = .circular
        closeButton.target = self; closeButton.action = #selector(closePin); closeButton.isHidden = true; addSubview(closeButton)
    }
    @objc private func closePin() { window?.close() }
}
public final class PinnedImageWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [PinnedImageWindowController] = []
    public static func show(image: NSImage) {
        let controller = PinnedImageWindowController(image: image); open.append(controller)
        controller.showWindow(nil); controller.window?.makeKeyAndOrderFront(nil)
    }
    private init(image: NSImage) {
        let factor = min(1, 700 / max(image.size.width, image.size.height))
        let size = NSSize(width: max(120, image.size.width * factor), height: max(80, image.size.height * factor))
        let panel = PinPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isMovableByWindowBackground = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinView(frame: NSRect(origin: .zero, size: size)); view.image = image; view.configure(); panel.contentView = view
        super.init(window: panel); panel.delegate = self; panel.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    public func windowWillClose(_ notification: Notification) { Self.open.removeAll { $0 === self } }
}
