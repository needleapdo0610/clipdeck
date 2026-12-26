import AppKit
import ClipdeckCore
import ImageIO

private final class RegionPanel: NSPanel { override var canBecomeKey: Bool { true } }

final class RegionSelectorOverlay {
    struct Result { let screen: NSScreen; let rect: CGRect; let image: CGImage? }
    private var panels: [RegionPanel] = []
    private let completion: (Result?) -> Void
    private var finished = false
    init(completion: @escaping (Result?) -> Void) { self.completion = completion }

    func start(allowTransparent: Bool, onSnapshotFailure: @escaping () -> Void) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { onSnapshotFailure(); return }
        let primaryHeight = screens[0].frame.maxY
        let frames = screens.map(\.frame)
        DispatchQueue.global(qos: .userInitiated).async {
            let lock = NSLock()
            var images = [CGImage?](repeating: nil, count: frames.count)
            DispatchQueue.concurrentPerform(iterations: frames.count) { index in
                let frame = frames[index]
                let argument = "\(Int(frame.minX)),\(Int(primaryHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
                defer { try? FileManager.default.removeItem(at: url) }
                let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = ["-x", "-R", argument, url.path]
                do {
                    try task.run(); task.waitUntilExit()
                    guard task.terminationStatus == 0, let data = try? Data(contentsOf: url), !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
                    lock.lock(); images[index] = image; lock.unlock()
                } catch { return }
            }
            DispatchQueue.main.async {
                guard allowTransparent || images.allSatisfy({ $0 != nil }) else { onSnapshotFailure(); return }
                self.show(screens: screens, images: images)
            }
        }
    }
    private func show(screens: [NSScreen], images: [CGImage?]) {
        for (index, screen) in screens.enumerated() {
            let panel = RegionPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            panel.level = .screenSaver; panel.isOpaque = false; panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel.acceptsMouseMovedEvents = true; panel.ignoresMouseEvents = false
            let view = RegionSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), screen: screen, image: images[index])
            view.activate = { [weak panel, weak view] in guard let panel, let view, !panel.isKeyWindow else { return }; panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view) }
            view.complete = { [weak self] rect in self?.finish(rect.map { Result(screen: screen, rect: $0, image: images[index]) }) }
            panel.contentView = view; panels.append(panel); panel.orderFrontRegardless(); panel.invalidateCursorRects(for: view)
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.set()
        let index = screens.firstIndex { $0.frame.contains(NSEvent.mouseLocation) } ?? 0
        panels[index].makeKeyAndOrderFront(nil); panels[index].makeFirstResponder(panels[index].contentView)
    }
    private func finish(_ result: Result?) {
        guard !finished else { return }; finished = true
        panels.forEach { $0.orderOut(nil) }; panels.removeAll(); NSCursor.arrow.set(); completion(result)
    }
}

private final class RegionSelectionView: NSView {
    let screen: NSScreen
    let snapshot: CGImage?
    var state: RegionSelectionState
    var activate: (() -> Void)?
    var complete: ((CGRect?) -> Void)?
    private var tracking: NSTrackingArea?
    private var lastMouse: CGPoint?
    private var mouseDownView: CGPoint?
    private var movedByKeyboard = false
    init(frame: CGRect, screen: NSScreen, image: CGImage?) {
        self.screen = screen; snapshot = image
        let mouse = NSEvent.mouseLocation
        state = RegionSelectionState(cursorPoint: CGPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY))
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area; super.updateTrackingAreas()
    }
    private func screenPoint(_ point: CGPoint) -> CGPoint { RegionSelectionMath.viewToScreen(point: point, viewportSize: bounds.size, zoomCenter: state.zoomCenter, zoom: state.zoom) }
    private func viewPoint(_ point: CGPoint) -> CGPoint { RegionSelectionMath.screenToView(point: point, viewportSize: bounds.size, zoomCenter: state.zoomCenter, zoom: state.zoom) }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if let snapshot {
            let source = RegionSelectionMath.visibleSourceRect(viewportSize: bounds.size, zoomCenter: state.zoomCenter, zoom: state.zoom)
            let crop = RegionSelectionMath.cropPixelRect(selectionInPoints: source, screenSizeInPoints: bounds.size, imagePixelSize: CGSize(width: snapshot.width, height: snapshot.height))
            if let image = snapshot.cropping(to: crop) { context.interpolationQuality = .none; context.draw(image, in: bounds) }
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        let path = NSBezierPath(rect: bounds)
        if let rect = state.selectionRect { let p = viewPoint(rect.origin); path.appendRect(CGRect(x: p.x, y: p.y, width: rect.width * state.zoom.scale, height: rect.height * state.zoom.scale)) }
        path.windingRule = .evenOdd; path.fill()
        let cursor = viewPoint(state.activePoint ?? state.cursorPoint)
        NSColor.white.withAlphaComponent(0.35).setStroke(); let guides = NSBezierPath(); guides.lineWidth = 0.5
        guides.move(to: CGPoint(x: cursor.x, y: 0)); guides.line(to: CGPoint(x: cursor.x, y: bounds.height)); guides.move(to: CGPoint(x: 0, y: cursor.y)); guides.line(to: CGPoint(x: bounds.width, y: cursor.y)); guides.stroke()
        if let rect = state.selectionRect {
            let p = viewPoint(rect.origin); let display = CGRect(x: p.x, y: p.y, width: rect.width * state.zoom.scale, height: rect.height * state.zoom.scale)
            NSColor.systemTeal.setStroke(); let border = NSBezierPath(rect: display); border.lineWidth = 1.5; border.stroke()
            NSColor.systemTeal.setFill(); for point in [CGPoint(x: display.minX, y: display.minY), CGPoint(x: display.maxX, y: display.minY), CGPoint(x: display.minX, y: display.maxY), CGPoint(x: display.maxX, y: display.maxY)] { NSBezierPath(rect: CGRect(x: point.x-2, y: point.y-2, width: 4, height: 4)).fill() }
        }
        let scale = screen.backingScaleFactor, dims = state.pixelDimensions(scaleFactor: scale)
        let size = state.anchorPoint == nil ? "" : " · \(dims.width) × \(dims.height) px"
        let label = "Z: \(state.zoom.label)\(size) · (\(Int((state.cursorPoint.x * scale).rounded())), \(Int((state.cursorPoint.y * scale).rounded())))\nZ Zoom · WASD/Arrows Nudge (⇧ 10px) · ↵ Confirm · Esc Cancel" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let labelSize = label.size(withAttributes: attributes); let width = min(bounds.width, labelSize.width + 24)
        let pill = CGRect(x: (bounds.width-width)/2, y: max(0, bounds.height-labelSize.height-28), width: width, height: labelSize.height+16)
        NSColor.black.withAlphaComponent(0.82).setFill(); NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill(); label.draw(at: CGPoint(x: pill.minX+12, y: pill.minY+8), withAttributes: attributes)
    }
    override func mouseEntered(with event: NSEvent) { activate?(); mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        activate?(); let point = convert(event.locationInWindow, from: nil)
        if lastMouse != point { movedByKeyboard = false; lastMouse = point; state.moveCursor(toScreenPoint: screenPoint(point), bounds: bounds); needsDisplay = true }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if state.anchorPoint != nil { confirm(); return }
        mouseDownView = point
        state.beginSelection(atScreenPoint: movedByKeyboard ? state.cursorPoint : screenPoint(point), bounds: bounds); needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) { let point = convert(event.locationInWindow, from: nil); lastMouse = point; movedByKeyboard = false; state.updateSelection(toScreenPoint: screenPoint(point), bounds: bounds); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        guard state.isDragging, let start = mouseDownView else { return }; state.finishDrag()
        let end = convert(event.locationInWindow, from: nil)
        if hypot(end.x-start.x, end.y-start.y) > 4 { confirm() }; needsDisplay = true
    }
    private func confirm() { if let rect = state.selectionRect, rect.width > 2, rect.height > 2 { complete?(rect) } }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: complete?(nil)
        case 6: state.toggleZoom(bounds: bounds)
        case 13,126,1,125,0,123,2,124:
            let direction: NudgeDirection = switch event.keyCode { case 13,126: .up; case 1,125: .down; case 0,123: .left; default: .right }
            state.nudge(direction: direction, largeStep: event.modifierFlags.contains(.shift), scaleFactor: screen.backingScaleFactor, bounds: bounds); movedByKeyboard = true
        case 36,49:
            if state.anchorPoint == nil { state.beginSelection(atScreenPoint: state.cursorPoint, bounds: bounds); state.finishDrag() } else { confirm() }
        default: super.keyDown(with: event)
        }
        needsDisplay = true
    }
}
