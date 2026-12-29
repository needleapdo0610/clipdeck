import AppKit
import ApplicationServices
import ClipdeckCore
import ImageIO

private final class CaptureHUD: NSPanel {
    var stop: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 36 || event.keyCode == 53 { stop?() } else { super.keyDown(with: event) } }
}
public final class ScreenshotCaptureManager: NSObject {
    private let saveClip: (Data, String) -> Void
    private let copyText: (String) -> Void
    /// Called right before the annotation editor opens, so the drawer (which floats above it) can step aside.
    var onWillOpenEditor: (() -> Void)?
    private let settings: () -> ScreenshotSettings
    private var overlay: RegionSelectorOverlay?
    private var hud: CaptureHUD?
    private var frames: [CGImage] = []
    private var selection: NSRect = .zero
    private var timer: Timer?
    private var capturing = false
    private var autoScroll = false
    private let counter = NSTextField(labelWithString: "Frames: 0")
    public init(settings: @escaping () -> ScreenshotSettings, saveClip: @escaping (Data, String) -> Void, copyText: @escaping (String) -> Void) { self.settings = settings; self.saveClip = saveClip; self.copyText = copyText }
    public func captureRegion() { selectRegion(ocr: false, scrolling: false) }
    public func captureWindow() { capture(arguments: ["-i", "-W", "-r"], ocr: false) }
    public func captureOCR() { selectRegion(ocr: true, scrolling: false) }
    private func capture(arguments: [String], ocr: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = Self.runCapture(arguments), let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            if ocr { let text = OCRService().recognizeTextOrQR(in: image); DispatchQueue.main.async { if let text, !text.isEmpty { self.copyText(text) } else { FloatingToast.show("No text detected") } }; return }
            DispatchQueue.main.async { self.openEditor(image: image, title: "Screenshot", commitsUnmodifiedCopy: true) }
        }
    }
    private static func runCapture(_ arguments: [String]) -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = arguments + [url.path]
        do { try task.run(); task.waitUntilExit(); guard task.terminationStatus == 0, let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }; return data } catch { NSLog("Clipdeck capture failed: %@", error.localizedDescription); return nil }
    }
    public func openEditor(image: CGImage, title: String?) { openEditor(image: image, title: title, commitsUnmodifiedCopy: false) }
    /// Fresh captures are not in history yet, so their editor commits the image on Copy even when nothing was edited.
    private func openEditor(image: CGImage, title: String?, commitsUnmodifiedCopy: Bool) { onWillOpenEditor?(); AnnotationEditorWindowController.show(image: image, title: title, settings: settings, onCommitClip: saveClip, onOCRText: copyText, commitsUnmodifiedCopy: commitsUnmodifiedCopy) }
    public func captureScrolling() { selectRegion(ocr: false, scrolling: true) }
    private func selectRegion(ocr: Bool, scrolling: Bool) {
        guard overlay == nil, hud == nil else { return }
        let selector = RegionSelectorOverlay { [weak self] result in
            guard let self else { return }; self.overlay = nil
            guard let result else { return }
            if scrolling {
                self.beginScrolling(result.rect.offsetBy(dx: result.screen.frame.minX, dy: result.screen.frame.minY)); return
            }
            guard let image = result.image else { return }
            let crop = RegionSelectionMath.cropPixelRect(selectionInPoints: result.rect, screenSizeInPoints: result.screen.frame.size, imagePixelSize: CGSize(width: image.width, height: image.height))
            guard !crop.isEmpty, let cropped = image.cropping(to: crop) else { return }
            if ocr {
                DispatchQueue.global(qos: .userInitiated).async {
                    let text = OCRService().recognizeTextOrQR(in: cropped)
                    DispatchQueue.main.async { if let text, !text.isEmpty { self.copyText(text) } else { FloatingToast.show("No text detected") } }
                }
            } else if AnnotationRenderer.encodePNG(cropped) != nil {
                self.openEditor(image: cropped, title: "Screenshot", commitsUnmodifiedCopy: true)
            }
        }
        overlay = selector
        selector.start(allowTransparent: scrolling) { [weak self] in
            guard let self else { return }; self.overlay = nil
            if !scrolling { self.capture(arguments: ["-i", "-r"], ocr: ocr) }
        }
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
        DispatchQueue.global(qos: .userInitiated).async { let result = ScrollingStitcher.stitch(frames: captured); guard let image = result.image, let data = AnnotationRenderer.encodePNG(image) else { DispatchQueue.main.async { FloatingToast.show("Could not stitch frames") }; return }; DispatchQueue.main.async { self.openEditor(image: image, title: "Scrolling Screenshot", commitsUnmodifiedCopy: true) } }
    }
}
