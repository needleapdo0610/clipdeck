import AppKit
import ApplicationServices
import ClipdeckCore
import ImageIO

private final class SelectionView: NSView {
    var start: NSPoint?
    var end: NSPoint?
    var completion: ((NSRect?) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill(); bounds.fill()
        guard let start, let end else { return }
        let rect = NSRect(x: min(start.x,end.x), y: min(start.y,end.y), width: abs(start.x-end.x), height: abs(start.y-end.y))
        NSColor.clear.setFill(); rect.fill(using: .copy); NSColor.systemTeal.setStroke(); NSBezierPath(rect: rect).stroke()
        let label = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        label.draw(at: NSPoint(x: rect.minX+4, y: rect.minY+4), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
    }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil); end = start; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) { end = convert(event.locationInWindow, from: nil); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        guard let start, let end, let window else { return }
        let rect = NSRect(x: min(start.x,end.x), y: min(start.y,end.y), width: abs(start.x-end.x), height: abs(start.y-end.y))
        completion?(rect.width > 10 && rect.height > 10 ? window.convertToScreen(rect) : nil)
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { completion?(nil) } else { super.keyDown(with: event) } }
}
private final class SelectionPanel: NSPanel { override var canBecomeKey: Bool { true } }
private final class CaptureHUD: NSPanel {
    var stop: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 36 || event.keyCode == 53 { stop?() } else { super.keyDown(with: event) } }
}
public final class ScreenshotCaptureManager: NSObject {
    private let saveClip: (Data, String) -> Void
    private let copyText: (String) -> Void
    private let settings: () -> ScreenshotSettings
    private var overlay: NSPanel?
    private var hud: CaptureHUD?
    private var frames: [CGImage] = []
    private var selection: NSRect = .zero
    private var timer: Timer?
    private var capturing = false
    private var autoScroll = false
    private let counter = NSTextField(labelWithString: "Frames: 0")
    public init(settings: @escaping () -> ScreenshotSettings, saveClip: @escaping (Data, String) -> Void, copyText: @escaping (String) -> Void) { self.settings = settings; self.saveClip = saveClip; self.copyText = copyText }
    public func captureRegion() { capture(arguments: ["-i", "-r"], ocr: false) }
    public func captureWindow() { capture(arguments: ["-i", "-W", "-r"], ocr: false) }
    public func captureOCR() { capture(arguments: ["-i", "-r"], ocr: true) }
    private func capture(arguments: [String], ocr: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = Self.runCapture(arguments), let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            if ocr { let text = OCRService().recognizeTextOrQR(in: image); DispatchQueue.main.async { if let text, !text.isEmpty { self.copyText(text) } else { FloatingToast.show("No text detected") } }; return }
            DispatchQueue.main.async { self.saveClip(data, "Screenshot"); self.openEditor(image: image, title: "Screenshot") }
        }
    }
    private static func runCapture(_ arguments: [String]) -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = arguments + [url.path]
        do { try task.run(); task.waitUntilExit(); guard task.terminationStatus == 0, let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }; return data } catch { NSLog("Clipdeck capture failed: %@", error.localizedDescription); return nil }
    }
    public func openEditor(image: CGImage, title: String?) { AnnotationEditorWindowController.show(image: image, title: title, settings: settings, onCommitClip: saveClip, onOCRText: copyText) }
    public func captureScrolling() {
        guard overlay == nil, hud == nil, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.level = .screenSaver; panel.isOpaque = false; panel.backgroundColor = .clear; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size)); panel.contentView = view; overlay = panel
        view.completion = { [weak self] rect in self?.overlay?.orderOut(nil); self?.overlay = nil; if let rect { self?.beginScrolling(rect) } }
        NSApp.activate(ignoringOtherApps: true); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view)
    }
    private func beginScrolling(_ rect: NSRect) {
        selection = rect; frames = []; capturing = false; autoScroll = false; counter.stringValue = "Frames: 0"
        let panel = CaptureHUD(contentRect: NSRect(x: 0, y: 0, width: 380, height: 45), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        let size = panel.frame.size, gap: CGFloat = 8
        let candidates = [NSPoint(x: rect.minX, y: rect.minY-size.height-gap), NSPoint(x: rect.minX, y: rect.maxY+gap), NSPoint(x: rect.maxX+gap, y: rect.minY), NSPoint(x: rect.minX-size.width-gap, y: rect.minY)]
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        if let origin = candidates.first(where: { point in let frame = NSRect(origin: point, size: size); return visibleFrames.contains { $0.contains(frame) } }) { panel.setFrameOrigin(origin) }
        else if let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) { panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY-size.height)) }
        panel.title = "Scrolling Capture"; panel.level = .floating; panel.hidesOnDeactivate = false
        let stack = NSStackView(); stack.orientation = .horizontal; stack.spacing = 8; stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8); stack.frame = panel.contentView!.bounds; stack.autoresizingMask = [.width, .height]
        stack.addArrangedSubview(counter); stack.addArrangedSubview(NSButton(title: "Auto Scroll", target: self, action: #selector(toggleAuto))); stack.addArrangedSubview(NSButton(title: "Capture Frame", target: self, action: #selector(captureFrame))); stack.addArrangedSubview(NSButton(title: "Stop & Stitch", target: self, action: #selector(stopScrolling)))
        panel.contentView?.addSubview(stack); panel.stop = { [weak self] in self?.stopScrolling() }; hud = panel; panel.orderFrontRegardless(); captureFrame()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in guard let self else { return }; if self.autoScroll { self.sendScroll() }; self.captureFrame() }
    }
    @objc private func toggleAuto() { guard AXIsProcessTrusted() else { FloatingToast.show("Enable Accessibility for Auto Scroll"); return }; autoScroll.toggle() }
    private var cgSelection: CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: selection.minX, y: primaryHeight-selection.maxY, width: selection.width, height: selection.height)
    }
    private func sendScroll() {
        let point = CGPoint(x: cgSelection.midX, y: cgSelection.midY)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -100, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    }
    @objc private func captureFrame() {
        guard !capturing, hud != nil else { return }; capturing = true
        let rect = cgSelection
        let argument = "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
        // Also hide the HUD while capturing, including when there is no room outside the selection.
        hud?.orderOut(nil)
        DispatchQueue.global(qos: .userInitiated).async { let data = Self.runCapture(["-x", "-R", argument]); let image = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }; DispatchQueue.main.async { self.capturing = false; guard let hud = self.hud else { return }; hud.orderFrontRegardless(); guard let image else { return }; self.frames.append(image); self.counter.stringValue = "Frames: \(self.frames.count)" } }
    }
    @objc private func stopScrolling() {
        timer?.invalidate(); timer = nil; hud?.orderOut(nil); hud = nil; let captured = frames; frames = []
        guard !captured.isEmpty else { FloatingToast.show("No frames captured"); return }
        DispatchQueue.global(qos: .userInitiated).async { let result = ScrollingStitcher.stitch(frames: captured); guard let image = result.image, let data = AnnotationRenderer.encodePNG(image) else { DispatchQueue.main.async { FloatingToast.show("Could not stitch frames") }; return }; DispatchQueue.main.async { self.saveClip(data, "Scrolling Screenshot"); self.openEditor(image: image, title: "Scrolling Screenshot") } }
    }
}
