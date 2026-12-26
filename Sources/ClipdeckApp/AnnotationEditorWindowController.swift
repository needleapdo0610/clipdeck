import AppKit
import ClipdeckCore

private final class EditorWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    var copyHandler: (() -> Bool)?
    var keyUpHandler: ((NSEvent) -> Bool)?
    var escapeHandler: (() -> Void)?
    override func keyUp(with event: NSEvent) { if keyUpHandler?(event) != true { super.keyUp(with: event) } }
    override func cancelOperation(_ sender: Any?) { escapeHandler?() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 { escapeHandler?(); return }
        if event.type == .keyUp && event.keyCode == 49 && keyUpHandler?(event) == true { return }
        super.sendEvent(event)
    }
    override func keyDown(with event: NSEvent) { if keyHandler?(event) != true { super.keyDown(with: event) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { keyHandler?(event) == true || super.performKeyEquivalent(with: event) }
    /// Menu routing (Edit > Copy) lands here when the canvas is the first responder.
    @objc func copy(_ sender: Any?) { if copyHandler?() != true { nextResponder?.tryToPerform(#selector(NSText.copy(_:)), with: sender) } }
}

final class AnnotationCanvasView: NSView, NSTextFieldDelegate {
    private var bases: [CGImage]
    var image: CGImage { bases[min(document.baseIndex, bases.count - 1)] }
    var document: AnnotationDocument { didSet { renderedImage = AnnotationRenderer.render(baseImage: image, document: document); needsDisplay = true } }
    var showsCheckerboard = false
    var cutoutPreview: CGImage?
    var cutoutBox: CGRect?
    var onCutoutRequest: ((CGRect, Bool) -> Void)?
    var brushCursor: CGPoint?
    private var eraseColor: AnnotationColor = .white
    private var textCancelled = false
    private(set) var renderedImage: CGImage?
    var onColorChange: (() -> Void)?
    var tool: AnnotationTool = AnnotationTool.editorDefault { didSet { window?.invalidateCursorRects(for: self); needsDisplay = true } }
    var temporaryPan = false { didSet { window?.invalidateCursorRects(for: self); needsDisplay = true } }
    private var isPanning: Bool { tool == .pan || temporaryPan }
    private var panOffset = CGPoint.zero
    private var panStartOffset = CGPoint.zero
    private var panDragging = false
    private var originalItem: AnnotationItem?
    private var previewItem: AnnotationItem?
    private var dragHandle: AnnotationHandle?
    private var editingItem: AnnotationItem?
    override func resetCursorRects() { addCursorRect(bounds, cursor: isPanning ? (panDragging ? .closedHand : .openHand) : (tool == .select ? .arrow : .crosshair)) }
    override func cancelOperation(_ sender: Any?) { (window as? EditorWindow)?.escapeHandler?() }
    var color: AnnotationColor = .red { didSet { onColorChange?() } }
    var stroke: CGFloat = 3
    var zoom: CGFloat? = nil { didSet { clampPan(); needsDisplay = true } }
    var selected: UUID?
    var crop: CGRect?
    var onChange: (() -> Void)?
    private var dragStartView: CGPoint?
    private var start: CGPoint?
    private var current: CGPoint?
    private var points: [CGPoint] = []
    private var textOrigin: CGPoint?
    private var textField: NSTextField?
    override var acceptsFirstResponder: Bool { true }
    @objc func copy(_ sender: Any?) {
        if (window as? EditorWindow)?.copyHandler?() == true { return }
        (window?.firstResponder as? NSTextView)?.copy(sender)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(image: CGImage) { bases = [image]; document = AnnotationDocument(canvasSize: CGSize(width: image.width, height: image.height)); renderedImage = image; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    var displayScale: CGFloat {
        guard let renderedImage, bounds.width > 0, bounds.height > 0 else { return 1 }
        return zoom ?? min(bounds.width / CGFloat(renderedImage.width), bounds.height / CGFloat(renderedImage.height))
    }
    private var imageRect: CGRect {
        guard let renderedImage else { return .zero }
        let size = CGSize(width: renderedImage.width, height: renderedImage.height)
        let scale = displayScale
        let offset = AnnotationPan.clamp(panOffset, imageSize: CGSize(width: size.width*scale, height: size.height*scale), viewSize: bounds.size)
        return CGRect(x: (bounds.width-size.width*scale)/2 + offset.x, y: (bounds.height-size.height*scale)/2 + offset.y, width: size.width*scale, height: size.height*scale)
    }
    override func layout() { super.layout(); clampPan() }
    private func clampPan() {
        guard let renderedImage else { return }
        panOffset = AnnotationPan.clamp(panOffset, imageSize: CGSize(width: CGFloat(renderedImage.width)*displayScale, height: CGFloat(renderedImage.height)*displayScale), viewSize: bounds.size)
    }
    // Rendered pixels use the same bottom-left origin as the document and AppKit.
    private func pixel(_ point: NSPoint) -> CGPoint {
        guard let renderedImage, imageRect.width > 0, imageRect.height > 0 else { return .zero }
        let rect = imageRect
        return CGPoint(x: min(CGFloat(renderedImage.width), max(0, (point.x-rect.minX)*CGFloat(renderedImage.width)/rect.width)), y: min(CGFloat(renderedImage.height), max(0, (point.y-rect.minY)*CGFloat(renderedImage.height)/rect.height)))
    }
    private func viewPoint(_ point: CGPoint) -> CGPoint {
        guard let renderedImage else { return .zero }; let r = imageRect
        return CGPoint(x: r.minX + point.x*r.width/CGFloat(renderedImage.width), y: r.minY + point.y*r.height/CGFloat(renderedImage.height))
    }
    private var sourceRect: CGRect {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return (document.cropRect?.standardized.intersection(bounds) ?? bounds).integral
    }
    private func documentPoint(_ point: CGPoint) -> CGPoint {
        let rect = sourceRect, padding = document.backdrop.enabled ? max(0, document.backdrop.padding) : 0
        let x = point.x-padding, y = point.y-padding
        let p: CGPoint
        switch document.rotationSteps {
        case 1: p = CGPoint(x: rect.width-y, y: x)
        case 2: p = CGPoint(x: rect.width-x, y: rect.height-y)
        case 3: p = CGPoint(x: y, y: rect.height-x)
        default: p = CGPoint(x: x, y: y)
        }
        return CGPoint(x: rect.minX + min(rect.width, max(0, p.x)), y: rect.minY + min(rect.height, max(0, p.y)))
    }
    func applySelectedCrop() {
        guard let crop, !crop.isEmpty else { return }
        let a = documentPoint(crop.origin), b = documentPoint(CGPoint(x: crop.maxX, y: crop.maxY))
        let rect = CGRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y).standardized
        if !rect.isEmpty { document.applyCrop(rect) }
        self.crop = nil; needsDisplay = true
    }
    func imageForOCR() -> CGImage? {
        guard let image = renderedImage else { return nil }
        guard let crop, !crop.isEmpty else { return image }
        let area = crop.standardized.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !area.isNull, !area.isEmpty else { return nil }
        return image.cropping(to: CGRect(x: area.minX, y: CGFloat(image.height)-area.maxY, width: area.width, height: area.height))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill(); bounds.fill()
        if showsCheckerboard { drawCheckerboard(in: imageRect) }
        var displayed = renderedImage
        if let previewItem {
            var preview = document; preview.updateAnnotation(previewItem)
            displayed = AnnotationRenderer.render(baseImage: image, document: preview)
        } else if let a = activeItem() {
            var preview = document; preview.addAnnotation(a)
            displayed = AnnotationRenderer.render(baseImage: image, document: preview)
        }
        if let displayed { NSImage(cgImage: displayed, size: NSSize(width: displayed.width, height: displayed.height)).draw(in: imageRect) }
        if tool == .select, let item = previewItem ?? document.annotations.first(where: { $0.id == selected }) {
            let handles = AnnotationGeometry.handles(of: item)
            let r = AnnotationGeometry.bounds(of: item)
            let corners = [CGPoint(x:r.minX,y:r.minY), CGPoint(x:r.maxX,y:r.minY), CGPoint(x:r.maxX,y:r.maxY), CGPoint(x:r.minX,y:r.maxY)].map { viewPoint(documentToRendered($0)) }
            let outline = NSBezierPath()
            if handles.count == 2 { outline.move(to: viewPoint(documentToRendered(handles[0].1))); outline.line(to: viewPoint(documentToRendered(handles[1].1))) }
            else { outline.move(to: corners[0]); for corner in corners.dropFirst() { outline.line(to: corner) }; outline.close() }
            NSColor.white.setStroke(); outline.lineWidth = 3; outline.stroke()
            EditorPalette.primary.setStroke(); outline.lineWidth = 1.5; outline.stroke()
            for (_, point) in handles {
                let p = viewPoint(documentToRendered(point))
                let handle = NSBezierPath(ovalIn: NSRect(x:p.x-4,y:p.y-4,width:8,height:8))
                NSColor.white.setFill(); handle.fill(); EditorPalette.primary.setStroke(); handle.lineWidth = 1.5; handle.stroke()
            }
        }
        if let crop {
            let a = viewPoint(crop.origin), b = viewPoint(CGPoint(x: crop.maxX, y: crop.maxY))
            NSColor.systemYellow.setStroke(); let path = NSBezierPath(rect: NSRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y)); path.lineWidth = 2; path.stroke()
        }
        if tool == .pixelate, let start, let current {
            let a = viewPoint(documentToRendered(start)), b = viewPoint(documentToRendered(current))
            let rect = NSRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y).standardized
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: rect); path.lineWidth = 1.5; path.setLineDash([5, 4], count: 2, phase: 0); path.stroke()
        }
        if let cutoutPreview {
            NSImage(cgImage: cutoutPreview, size: NSSize(width: cutoutPreview.width, height: cutoutPreview.height)).draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 0.45)
        }
        if let cutoutBox {
            let a = viewPoint(cutoutBox.origin), b = viewPoint(CGPoint(x: cutoutBox.maxX, y: cutoutBox.maxY))
            let rect = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x-a.x), height: abs(b.y-a.y)).insetBy(dx: -2, dy: -2)
            EditorPalette.primary.setStroke()
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6); path.lineWidth = 2; path.stroke()
        }
        if let brushCursor, tool == .erase || tool == .mosaicBrush || tool == .pen {
            let width = brushWidthInView()
            let circle = NSRect(x: brushCursor.x - width/2, y: brushCursor.y - width/2, width: width, height: width)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            let ring = NSBezierPath(ovalIn: circle); ring.lineWidth = 1.5; ring.stroke()
            NSColor.black.withAlphaComponent(0.45).setStroke()
            let inner = NSBezierPath(ovalIn: circle.insetBy(dx: -1, dy: -1)); inner.lineWidth = 1; inner.stroke()
        }
    }
    private func drawCheckerboard(in rect: CGRect) {
        let cell: CGFloat = 8
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        var y = rect.minY, row = 0
        while y < rect.maxY {
            var x = rect.minX, col = 0
            while x < rect.maxX {
                ((row + col) % 2 == 0 ? NSColor(calibratedWhite: 0.82, alpha: 1) : NSColor(calibratedWhite: 0.62, alpha: 1)).setFill()
                NSRect(x: x, y: y, width: cell, height: cell).fill()
                x += cell; col += 1
            }
            y += cell; row += 1
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    private func brushWidthInView() -> CGFloat {
        let pixels: CGFloat
        switch tool {
        case .erase: pixels = AnnotationBrush.eraserWidth(forStroke: stroke)
        case .mosaicBrush: pixels = AnnotationBrush.mosaicWidth(forStroke: stroke)
        default: pixels = stroke
        }
        return max(6, pixels * displayScale)
    }
    /// Maps a document point back to rendered-image pixels for overlays. Falls back to the point when the image is untransformed.
    private func documentToRendered(_ point: CGPoint) -> CGPoint {
        let r = sourceRect, padding = document.backdrop.enabled ? max(0, document.backdrop.padding) : 0
        let x = point.x-r.minX, y = point.y-r.minY
        switch document.rotationSteps {
        case 1: return CGPoint(x: y+padding, y: r.width-x+padding)
        case 2: return CGPoint(x: r.width-x+padding, y: r.height-y+padding)
        case 3: return CGPoint(x: r.height-y+padding, y: x+padding)
        default: return CGPoint(x: x+padding, y: y+padding)
        }
    }
    func replaceBase(with image: CGImage) {
        bases.append(image)
        showsCheckerboard = true
        document.replaceBase(index: bases.count - 1, canvasSize: CGSize(width: image.width, height: image.height))
        clearCutoutPreview()
    }
    func clearCutoutPreview() { cutoutPreview = nil; cutoutBox = nil; needsDisplay = true }
    private func activeItem() -> AnnotationItem? {
        guard let start, let current else { return nil }
        let rect = CGRect(x: start.x, y: start.y, width: current.x-start.x, height: current.y-start.y).standardized
        let kind: AnnotationKind
        switch tool {
        case .arrow: kind = .arrow(start: start, end: current)
        case .line: kind = .line(start: start, end: current)
        case .rectangle: kind = .rectangle(rect: rect, cornerRadius: 8)
        case .ellipse: kind = .ellipse(rect: rect)
        case .pen: kind = .pen(points: points)
        case .highlighter: kind = .highlighter(points: points)
        case .spotlight: kind = .spotlight(rect: rect)
        case .pixelate: kind = .pixelate(rect: rect, scale: 12)
        case .blur: kind = .blur(rect: rect, radius: 10)
        case .erase: kind = .eraserStroke(points: points, fillColor: eraseColor)
        case .mosaicBrush: kind = .mosaicBrush(points: points, scale: 14)
        case .ruler: kind = .ruler(start: start, end: current)
        default: return nil
        }
        let width: CGFloat
        switch tool {
        case .erase: width = AnnotationBrush.eraserWidth(forStroke: stroke)
        case .mosaicBrush: width = AnnotationBrush.mosaicWidth(forStroke: stroke)
        default: width = stroke
        }
        return AnnotationItem(kind: kind, color: color, strokeWidth: width)
    }

    override func mouseDown(with event: NSEvent) {
        if textField != nil { commitText(cancel: false) }
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        if isPanning { dragStartView = location; panStartOffset = panOffset; panDragging = true; window?.invalidateCursorRects(for: self); NSCursor.closedHand.set(); return }
        guard imageRect.contains(location) else { if tool == .select { selected = nil; needsDisplay = true }; return }
        let renderedPoint = pixel(location)
        let p = tool == .crop ? renderedPoint : documentPoint(renderedPoint)
        dragStartView = location
        brushCursor = location
        switch tool {
        case .select:
            let existing = document.annotations.first { $0.id == selected }
            dragHandle = existing.flatMap { AnnotationGeometry.hitHandle(of: $0, point: p, tolerance: 8 / displayScale) }
            if dragHandle == nil { selected = document.hitTest(point: p, tolerance: 5 / displayScale) }
            originalItem = document.annotations.first { $0.id == selected }
            if event.clickCount == 2, let item = originalItem, case let .text(origin, _, _, _) = item.kind {
                beginText(at: viewPoint(documentToRendered(origin)), origin: origin, item: item)
                originalItem = nil
            }
        case .eyedropper: sample(renderedPoint)
        case .counter: document.addAnnotation(AnnotationItem(kind: .counter(center: p, number: document.nextCounterNumber), color: color, strokeWidth: stroke))
        case .text: beginText(at: location, origin: p)
        case .cutout:
            clearCutoutPreview()
            start = renderedPoint; current = renderedPoint
        default:
            start = p; current = p; points = [p]; if tool == .crop { crop = nil }
            if tool == .erase, let rendered = renderedImage {
                eraseColor = AnnotationRenderer.localBackgroundColor(in: rendered, around: renderedPoint)
            }
        }
        needsDisplay = true
        onChange?()
    }
    private func beginText(at location: CGPoint, origin: CGPoint, item: AnnotationItem? = nil) {
        editingItem = item
        textField?.removeFromSuperview()
        let fontSize: CGFloat
        if let item, case let .text(_, _, size, _) = item.kind { fontSize = size } else { fontSize = AnnotationBrush.textSize(forStroke: stroke) }
        let size = fontSize * max(displayScale, 0.5)
        let field = NSTextField(frame: NSRect(x: location.x, y: location.y - 4, width: max(220, size * 10), height: size + 14))
        field.delegate = self
        field.font = .systemFont(ofSize: size, weight: .semibold)
        let textColor = item?.color ?? color
        field.textColor = NSColor(srgbRed: textColor.r, green: textColor.g, blue: textColor.b, alpha: 1)
        if let item, case let .text(_, text, _, _) = item.kind { field.stringValue = text }
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.28)
        field.isBordered = false
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = 6
        field.layer?.borderWidth = 1
        field.layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        field.placeholderString = "Text"
        addSubview(field); textField = field; textOrigin = origin; textCancelled = false
        window?.makeFirstResponder(field)
    }
    func commitText(cancel: Bool) {
        guard let field = textField else { return }
        let value = field.stringValue
        let origin = textOrigin
        field.removeFromSuperview(); textField = nil; textOrigin = nil
        if !cancel, let origin {
            if var item = editingItem, case let .text(_, _, size, background) = item.kind {
                if value.isEmpty { document.removeAnnotation(item.id); selected = nil }
                else { item.kind = .text(origin: origin, text: value, fontSize: size, hasBackground: background); document.updateAnnotation(item) }
            } else if !value.isEmpty {
                document.addAnnotation(AnnotationItem(kind: .text(origin: origin, text: value, fontSize: AnnotationBrush.textSize(forStroke: stroke), hasBackground: false), color: color, strokeWidth: stroke))
            }
        }
        editingItem = nil
        needsDisplay = true
        onChange?()
    }
    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        brushCursor = location
        if panDragging, let start = dragStartView {
            panOffset = CGPoint(x: panStartOffset.x+location.x-start.x, y: panStartOffset.y+location.y-start.y); clampPan(); needsDisplay = true; return
        }
        if let item = originalItem, let startView = dragStartView {
            let p = documentPoint(pixel(location)), initial = documentPoint(pixel(startView))
            previewItem = dragHandle.map { AnnotationGeometry.resized(item, handle: $0, to: p) } ?? AnnotationGeometry.translated(item, by: CGPoint(x:p.x-initial.x,y:p.y-initial.y))
            needsDisplay = true; return
        }
        guard let start else { needsDisplay = true; return }
        let renderedPoint = pixel(location)
        let p = tool == .crop || tool == .cutout ? renderedPoint : documentPoint(renderedPoint)
        current = p; points.append(p)
        if tool == .crop { crop = CGRect(x: start.x, y: start.y, width: p.x-start.x, height: p.y-start.y).standardized }
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) {
        brushCursor = convert(event.locationInWindow, from: nil)
        if tool == .erase || tool == .mosaicBrush || tool == .pen { needsDisplay = true }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseUp(with event: NSEvent) {
        if panDragging { panDragging = false; dragStartView = nil; window?.invalidateCursorRects(for: self); NSCursor.openHand.set(); return }
        if let item = previewItem { document.updateAnnotation(item) }
        if originalItem != nil { originalItem = nil; previewItem = nil; dragHandle = nil; dragStartView = nil; needsDisplay = true; onChange?(); return }
        // Ignore accidental clicks so they never leave a stray arrowhead or 1px box.
        let endView = convert(event.locationInWindow, from: nil)
        let tooSmall = AnnotationDragThreshold.requiresDrag(tool) && dragStartView.map { !AnnotationDragThreshold.isDrag(from: $0, to: endView) } ?? false
        if tool == .cutout, let start, let current {
            let rect = CGRect(x: start.x, y: start.y, width: current.x - start.x, height: current.y - start.y).standardized
            let click = dragStartView.map { !AnnotationDragThreshold.isDrag(from: $0, to: endView) } ?? true
            onCutoutRequest?(click ? CGRect(x: current.x, y: current.y, width: 0, height: 0) : rect, click)
        } else if !tooSmall, let item = activeItem() {
            document.addAnnotation(item)
        }
        start = nil; current = nil; points = []; dragStartView = nil; needsDisplay = true
        onChange?()
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        commitText(cancel: textCancelled)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { textCancelled = true; window?.makeFirstResponder(self); return true }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { window?.makeFirstResponder(self); return true }
        return false
    }
    var isEditingText: Bool { textField != nil }
    var selectedTextLength: Int { (window?.firstResponder as? NSTextView)?.selectedRange().length ?? 0 }
    func sample(_ point: CGPoint) {
        if let rendered = renderedImage, let value = AnnotationRenderer.sampleColor(in: rendered, at: point) {
            color = value; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value.hexString, forType: .string); FloatingToast.show("Copied \(value.hexString)")
        }
    }
    func sampleMouse() { sample(pixel(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))) }
}

// MARK: - Toolbar controls

private enum EditorPalette {
    static let bar = NSColor(calibratedRed: 0.180, green: 0.204, blue: 0.251, alpha: 1)      // #2E3440
    static let footer = NSColor(calibratedRed: 0.153, green: 0.173, blue: 0.212, alpha: 1)   // #272C36
    static let accent = NSColor(calibratedRed: 0.369, green: 0.506, blue: 0.675, alpha: 1)   // #5E81AC
    static let primary = NSColor(calibratedRed: 0.298, green: 0.545, blue: 0.961, alpha: 1)  // #4C8BF5
    static let text = NSColor(calibratedRed: 0.925, green: 0.937, blue: 0.957, alpha: 1)     // #ECEFF4
    static let divider = NSColor.white.withAlphaComponent(0.12)
}

/// Borderless toolbar button with a rounded hover/active pill. Draws itself so AppKit never adds a focus ring.
class EditorBarButton: NSButton {
    enum Style { case icon, labeled, toggle, primary }
    var style: Style = .icon { didSet { needsDisplay = true } }
    var isActive = false { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var onHover: ((Bool) -> Void)?
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(style: Style, symbol: String? = nil, title: String = "", target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.style = style; self.symbolName = symbol; self.title = title; self.target = target; self.action = action
        isBordered = false; bezelStyle = .regularSquare; setButtonType(.momentaryChange)
        focusRingType = .none; imagePosition = .noImage
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var symbolSide: CGFloat { style == .icon ? 16 : 13 }
    private var titleFont: NSFont { .systemFont(ofSize: 12, weight: style == .primary ? .semibold : .medium) }
    override var intrinsicContentSize: NSSize {
        let textWidth = title.isEmpty ? 0 : (title as NSString).size(withAttributes: [.font: titleFont]).width
        switch style {
        case .icon: return NSSize(width: 30, height: 30)
        case .primary: return NSSize(width: ceil(textWidth) + (symbolName == nil ? 0 : 19) + 26, height: 30)
        case .labeled, .toggle: return NSSize(width: ceil(textWidth) + (symbolName == nil ? 0 : 18) + 18, height: 28)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; onHover?(true) }
    override func mouseExited(with event: NSEvent) { hovered = false; onHover?(false) }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        var foreground = EditorPalette.text.withAlphaComponent(0.86)
        if style == .primary {
            (hovered && isEnabled ? EditorPalette.primary.blended(withFraction: 0.12, of: .white) ?? EditorPalette.primary : EditorPalette.primary).setFill(); pill.fill()
            foreground = .white
        } else if isActive {
            (style == .toggle ? EditorPalette.accent.withAlphaComponent(0.55) : EditorPalette.accent).setFill(); pill.fill()
            if style == .toggle { EditorPalette.accent.setStroke(); pill.lineWidth = 1; pill.stroke() }
            foreground = .white
        } else if hovered && isEnabled {
            NSColor.white.withAlphaComponent(0.10).setFill(); pill.fill()
        } else if style == .labeled || style == .toggle {
            NSColor.white.withAlphaComponent(0.06).setFill(); pill.fill()
        }
        if !isEnabled { foreground = foreground.withAlphaComponent(0.55) }

        var symbol: NSImage?
        if let symbolName, let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: title.isEmpty ? toolTip : title) {
            let config = NSImage.SymbolConfiguration(pointSize: symbolSide - 2, weight: .medium).applying(NSImage.SymbolConfiguration(paletteColors: [foreground]))
            symbol = base.withSymbolConfiguration(config)
        }
        let textSize = title.isEmpty ? NSSize.zero : (title as NSString).size(withAttributes: [.font: titleFont])
        let symbolWidth = symbol == nil ? 0 : symbolSide
        let gap: CGFloat = symbol != nil && !title.isEmpty ? 5 : 0
        var x = (bounds.width - symbolWidth - gap - textSize.width) / 2
        if let symbol {
            let side = symbolSide
            symbol.draw(in: NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
            x += side + gap
        }
        if !title.isEmpty {
            (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - textSize.height) / 2), withAttributes: [.font: titleFont, .foregroundColor: foreground])
        }
    }
}

/// Draws a filled circle in the real swatch color, with a white ring when selected.
final class ColorSwatchButton: NSButton {
    var swatchColor: NSColor = .red { didSet { needsDisplay = true } }
    var isSelectedSwatch = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    init(color: NSColor, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        swatchColor = color; self.target = target; self.action = action
        isBordered = false; title = ""; setButtonType(.momentaryChange); focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat = 16
        let circle = NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        swatchColor.setFill(); NSBezierPath(ovalIn: circle).fill()
        NSColor.white.withAlphaComponent(hovered ? 0.55 : 0.25).setStroke()
        let edge = NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5)); edge.lineWidth = 1; edge.stroke()
        if isSelectedSwatch {
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3, dy: -3)); ring.lineWidth = 2; ring.stroke()
        }
    }
}

/// Stroke width option drawn as a dot whose size matches the stroke.
final class StrokeDotButton: NSButton {
    var dotDiameter: CGFloat = 4
    var isSelectedDot = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    init(diameter: CGFloat, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        dotDiameter = diameter; self.target = target; self.action = action
        isBordered = false; title = ""; setButtonType(.momentaryChange); focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        if isSelectedDot { EditorPalette.accent.setFill(); pill.fill() }
        else if hovered { NSColor.white.withAlphaComponent(0.10).setFill(); pill.fill() }
        (isSelectedDot ? NSColor.white : EditorPalette.text.withAlphaComponent(0.8)).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - dotDiameter / 2, y: bounds.midY - dotDiameter / 2, width: dotDiameter, height: dotDiameter)).fill()
    }
}

private final class BarBackgroundView: NSView {
    init(color: NSColor) { super.init(frame: .zero); wantsLayer = true; layer?.backgroundColor = color.cgColor; translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

private func makeDivider(height: CGFloat = 18) -> NSView {
    let view = NSView(); view.wantsLayer = true; view.layer?.backgroundColor = EditorPalette.divider.cgColor
    view.translatesAutoresizingMaskIntoConstraints = false
    view.widthAnchor.constraint(equalToConstant: 1).isActive = true
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    return view
}

private func makeRow(spacing: CGFloat) -> NSStackView {
    let row = NSStackView(); row.orientation = .horizontal; row.alignment = .centerY; row.spacing = spacing
    row.translatesAutoresizingMaskIntoConstraints = false
    return row
}

private func makeLabel(_ size: CGFloat, color: NSColor) -> NSTextField {
    let label = NSTextField(labelWithString: ""); label.font = .systemFont(ofSize: size); label.textColor = color
    label.lineBreakMode = .byTruncatingTail; label.translatesAutoresizingMaskIntoConstraints = false
    return label
}

public final class AnnotationEditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    private static var open: [AnnotationEditorWindowController] = []
    private static let toolSymbols: [AnnotationTool: String] = [
        .select: "cursorarrow", .pan: "hand.raised", .arrow: "arrow.up.right", .rectangle: "rectangle", .ellipse: "circle", .line: "line.diagonal",
        .pen: "pencil.tip", .highlighter: "highlighter", .text: "character.textbox", .counter: "1.circle",
        .pixelate: "square.grid.3x3.fill", .blur: "drop.fill", .erase: "eraser", .spotlight: "viewfinder",
        .mosaicBrush: "paintbrush.pointed", .cutout: "scissors",
        .crop: "crop", .ruler: "ruler", .eyedropper: "eyedropper",
    ]
    private static let toolGroups: [[AnnotationTool]] = [
        [.select, .pan],
        [.arrow, .rectangle, .pen, .text],
        [.erase, .pixelate, .mosaicBrush],
        [.cutout],
    ]
    private static let strokeWidths: [CGFloat] = [1, 3, 7]
    private var toolButtons: [AnnotationTool: EditorBarButton] = [:]
    private var colorButtons: [ColorSwatchButton] = []
    private var strokeButtons: [StrokeDotButton] = []
    private var undoButton: EditorBarButton!
    private var redoButton: EditorBarButton!
    private let hintLabel = makeLabel(12, color: EditorPalette.text.withAlphaComponent(0.78))
    private let sizeLabel = makeLabel(11, color: EditorPalette.text.withAlphaComponent(0.6))
    private let zoomLabel = makeLabel(11, color: EditorPalette.text.withAlphaComponent(0.8))
    private let canvas: AnnotationCanvasView
    private let settings: () -> ScreenshotSettings
    private let onCommitClip: (Data, String) -> Void
    private let onOCRText: (String) -> Void
    private var ocrPanel: NSView?
    private var ocrTextView: NSTextView?
    private var ocrCopySelectedButton: EditorBarButton?
    private var ocrCopyAllButton: EditorBarButton?
    private var ocrStatusLabel: NSTextField?
    private var canvasTrailing: NSLayoutConstraint?
    private var ocrRequestID = 0
    private var ocrHasText = false
    private var ocrPanelVisible: Bool { ocrPanel.map { !$0.isHidden } ?? false }
    public static func show(image: CGImage, title: String? = nil, settings: @escaping () -> ScreenshotSettings, onCommitClip: @escaping (Data, String) -> Void, onOCRText: @escaping (String) -> Void) {
        let controller = AnnotationEditorWindowController(image: image, title: title, settings: settings, onCommitClip: onCommitClip, onOCRText: onOCRText)
        open.append(controller); controller.showWindow(nil); NSApp.activate(ignoringOtherApps: true); controller.window?.makeKeyAndOrderFront(nil); controller.window?.makeFirstResponder(controller.canvas)
    }
    private init(image: CGImage, title: String?, settings: @escaping () -> ScreenshotSettings, onCommitClip: @escaping (Data, String) -> Void, onOCRText: @escaping (String) -> Void) {
        canvas = AnnotationCanvasView(image: image); self.settings = settings; self.onCommitClip = onCommitClip; self.onOCRText = onOCRText
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title ?? "Annotate Screenshot"; window.level = .floating; window.appearance = NSAppearance(named: .darkAqua); window.center()
        window.contentMinSize = NSSize(width: 900, height: 420)
        super.init(window: window); window.delegate = self; window.keyHandler = { [weak self] in self?.handle($0) ?? false }; window.copyHandler = { [weak self] in self?.performCopyShortcut() ?? false }; window.escapeHandler = { [weak self] in self?.escape() }; window.keyUpHandler = { [weak self] in self?.handleKeyUp($0) ?? false }; buildUI()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    public func windowWillClose(_ notification: Notification) { Self.open.removeAll { $0 === self } }

    private func buildUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true

        // Top bar: row 1 (history | grouped tools | actions) and row 2 (contextual options).
        let topBar = BarBackgroundView(color: EditorPalette.bar)
        let row1 = NSView(); row1.translatesAutoresizingMaskIntoConstraints = false

        let history = makeRow(spacing: 2)
        undoButton = EditorBarButton(style: .icon, symbol: "arrow.uturn.backward", target: self, action: #selector(undo))
        redoButton = EditorBarButton(style: .icon, symbol: "arrow.uturn.forward", target: self, action: #selector(redo))
        undoButton.toolTip = "Undo (⌘Z)"; redoButton.toolTip = "Redo (⇧⌘Z)"
        history.addArrangedSubview(undoButton); history.addArrangedSubview(redoButton)

        let tools = makeRow(spacing: 3)
        for (groupIndex, group) in Self.toolGroups.enumerated() {
            if groupIndex > 0 { tools.addArrangedSubview(makeDivider()); tools.setCustomSpacing(8, after: tools.arrangedSubviews[tools.arrangedSubviews.count - 2]); tools.setCustomSpacing(8, after: tools.arrangedSubviews.last!) }
            for tool in group {
                let button = EditorBarButton(style: .icon, symbol: Self.toolSymbols[tool], target: self, action: #selector(selectTool(_:)))
                button.tag = AnnotationTool.allCases.firstIndex(of: tool) ?? 0
                button.toolTip = "\(tool.displayName) (\(tool.shortcutHint))"
                button.setAccessibilityLabel(tool.displayName)
                button.onHover = { [weak self] inside in self?.showHint(for: inside ? tool : nil) }
                tools.addArrangedSubview(button); toolButtons[tool] = button
            }
        }

        let actions = makeRow(spacing: 6)
        for (title, symbol, tip, selector) in [("OCR", "text.viewfinder", "Copy recognized text (⌘E)", #selector(ocr)), ("Pin", "pin", "Pin as a floating window", #selector(pin)), ("Save", "square.and.arrow.down", "Save as PNG (⌘S)", #selector(saveImage))] {
            let button = EditorBarButton(style: .labeled, symbol: symbol, title: title, target: self, action: selector)
            button.toolTip = tip; actions.addArrangedSubview(button)
        }
        let copy = EditorBarButton(style: .primary, symbol: "doc.on.doc", title: "Copy", target: self, action: #selector(copyImage))
        copy.toolTip = "Copy & Close (⌘C)"; copy.title = "Copy"; actions.addArrangedSubview(copy)

        for view in [history, tools, actions] as [NSView] { row1.addSubview(view) }

        let row2 = makeRow(spacing: 4)
        for (index, color) in AnnotationColor.palette.enumerated() {
            let button = ColorSwatchButton(color: NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: color.a), target: self, action: #selector(selectColor(_:)))
            button.tag = index; button.toolTip = color.hexString; row2.addArrangedSubview(button); colorButtons.append(button)
        }
        row2.addArrangedSubview(makeDivider(height: 16)); row2.setCustomSpacing(10, after: colorButtons.last!); row2.setCustomSpacing(10, after: row2.arrangedSubviews.last!)
        for (index, diameter) in [CGFloat(4), 7, 11].enumerated() {
            let button = StrokeDotButton(diameter: diameter, target: self, action: #selector(strokeChanged(_:)))
            button.tag = index; button.toolTip = ["Thin stroke", "Medium stroke", "Thick stroke"][index]
            row2.addArrangedSubview(button); strokeButtons.append(button)
        }


        topBar.addSubview(row1); topBar.addSubview(row2)

        // Bottom status bar: tool hint | dimensions and zoom.
        let bottomBar = BarBackgroundView(color: EditorPalette.footer)
        let minus = EditorBarButton(style: .icon, symbol: "minus", target: self, action: #selector(zoomOut)); minus.toolTip = "Zoom out (⌘−)"
        let plus = EditorBarButton(style: .icon, symbol: "plus", target: self, action: #selector(zoomIn)); plus.toolTip = "Zoom in (⌘+)"
        let fit = EditorBarButton(style: .labeled, title: "Fit", target: self, action: #selector(zoomFit)); fit.toolTip = "Fit image to window (⌘1)"
        zoomLabel.alignment = .right
        let status = makeRow(spacing: 2)
        for view in [sizeLabel, minus, zoomLabel, plus, fit] as [NSView] { status.addArrangedSubview(view) }
        status.setCustomSpacing(14, after: sizeLabel)
        bottomBar.addSubview(hintLabel); bottomBar.addSubview(status)

        for view in [topBar, canvas, bottomBar] as [NSView] { canvas.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        installOCRPanel(in: root, topBar: topBar, bottomBar: bottomBar)
        canvasTrailing = canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor), topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor), topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            row1.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 6), row1.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12), row1.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            row1.heightAnchor.constraint(equalToConstant: 32),
            history.leadingAnchor.constraint(equalTo: row1.leadingAnchor), history.centerYAnchor.constraint(equalTo: row1.centerYAnchor),
            tools.centerXAnchor.constraint(equalTo: row1.centerXAnchor, constant: -55), tools.centerYAnchor.constraint(equalTo: row1.centerYAnchor),
            tools.leadingAnchor.constraint(greaterThanOrEqualTo: history.trailingAnchor, constant: 12),
            actions.trailingAnchor.constraint(equalTo: row1.trailingAnchor), actions.centerYAnchor.constraint(equalTo: row1.centerYAnchor),
            actions.leadingAnchor.constraint(greaterThanOrEqualTo: tools.trailingAnchor, constant: 12),
            row2.topAnchor.constraint(equalTo: row1.bottomAnchor, constant: 4), row2.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            row2.heightAnchor.constraint(equalToConstant: 28), row2.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -6),
            canvas.topAnchor.constraint(equalTo: topBar.bottomAnchor), canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor), canvasTrailing!,
            bottomBar.topAnchor.constraint(equalTo: canvas.bottomAnchor), bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor), bottomBar.heightAnchor.constraint(equalToConstant: 26),
            hintLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 12), hintLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            status.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -8), status.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: hintLabel.trailingAnchor, constant: 12),
            zoomLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
        ])
        canvas.onColorChange = { [weak self] in self?.refreshChrome() }
        canvas.onChange = { [weak self] in self?.refreshChrome() }
        canvas.onCutoutRequest = { [weak self] rect, click in self?.runCutout(selection: rect, click: click) }
        installCutoutPill()
        refreshChrome()
    }

    private func showHint(for hovered: AnnotationTool?) {
        let tool = hovered ?? canvas.tool
        hintLabel.stringValue = "\(tool.displayName) (\(tool.shortcutHint)) · \(tool.usageHint)"
    }

    private func refreshChrome() {
        for (tool, button) in toolButtons { button.isActive = tool == canvas.tool }
        for (index, button) in colorButtons.enumerated() { button.isSelectedSwatch = AnnotationColor.palette[index] == canvas.color }
        for (index, button) in strokeButtons.enumerated() { button.isSelectedDot = Self.strokeWidths[index] == canvas.stroke }
        undoButton.isEnabled = canvas.document.canUndo
        redoButton.isEnabled = canvas.document.canRedo
        showHint(for: nil); updateCutoutBanner()
        if let image = canvas.renderedImage { sizeLabel.stringValue = "\(image.width) × \(image.height) px" }
        zoomLabel.stringValue = "\(Int((canvas.displayScale * 100).rounded()))%"
    }

    private func setTool(_ tool: AnnotationTool) { canvas.tool = tool; refreshChrome() }
    @objc private func selectTool(_ sender: NSButton) { setTool(AnnotationTool.allCases[sender.tag]) }
    @objc private func selectColor(_ sender: NSButton) {
        canvas.color = AnnotationColor.palette[sender.tag]
        if let id = canvas.selected, var item = canvas.document.annotations.first(where: { $0.id == id }) { item.color = canvas.color; canvas.document.updateAnnotation(item); refreshChrome() }
    }
    @objc private func strokeChanged(_ sender: NSButton) {
        canvas.stroke = Self.strokeWidths[sender.tag]
        if let id = canvas.selected, var item = canvas.document.annotations.first(where: { $0.id == id }) {
            switch item.kind {
            case let .text(origin, text, _, background): item.kind = .text(origin: origin, text: text, fontSize: AnnotationBrush.textSize(forStroke: canvas.stroke), hasBackground: background)
            case .eraserStroke: item.strokeWidth = AnnotationBrush.eraserWidth(forStroke: canvas.stroke)
            case .mosaicBrush: item.strokeWidth = AnnotationBrush.mosaicWidth(forStroke: canvas.stroke)
            default: item.strokeWidth = canvas.stroke
            }
            canvas.document.updateAnnotation(item)
        }
        refreshChrome()
    }
    @objc private func backdrop() { var b = canvas.document.backdrop; if !b.enabled { b.enabled = true } else if let i = BackdropPreset.allCases.firstIndex(of: b.preset), i+1 < BackdropPreset.allCases.count { b.preset = BackdropPreset.allCases[i+1] } else { b.enabled = false }; canvas.document.setBackdrop(b); canvas.needsDisplay = true; refreshChrome() }
    @objc private func rotateImage() { canvas.document.rotateClockwise(); canvas.needsDisplay = true; refreshChrome() }
    @objc private func undo() { canvas.document.undo(); canvas.needsDisplay = true; refreshChrome() }
    @objc private func redo() { canvas.document.redo(); canvas.needsDisplay = true; refreshChrome() }
    @objc private func zoomOut() { canvas.zoom = max(0.1, canvas.displayScale / 1.25); refreshChrome() }
    @objc private func zoomIn() { canvas.zoom = min(8, canvas.displayScale * 1.25); refreshChrome() }
    @objc private func zoomFit() { canvas.zoom = nil; refreshChrome() }
    private func rendered() -> CGImage? { canvas.renderedImage }
    @objc private func pin() { if let image = rendered() { PinnedImageWindowController.show(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))) } }
    private var pendingCutout: CGImage?
    private var cutoutPill: NSStackView?
    private var cutoutBanner: NSTextField?
    private var cutoutMessage = "Drag a box around an object or click it to cut out"
    private var cutoutRequestID = 0
    private func updateCutoutBanner() {
        cutoutBanner?.stringValue = cutoutMessage
        cutoutBanner?.isHidden = canvas.tool != .cutout || pendingCutout != nil
    }

    private func installCutoutPill() {
        guard let root = window?.contentView else { return }
        let extract = EditorBarButton(style: .primary, title: "Extract", target: self, action: #selector(extractCutout))
        let copy = EditorBarButton(style: .labeled, title: "Copy PNG ⌘C", target: self, action: #selector(copyCutoutAndClose))
        let cancel = EditorBarButton(style: .labeled, title: "Cancel", target: self, action: #selector(cancelCutout))
        let pill = makeRow(spacing: 6)
        pill.addArrangedSubview(extract); pill.addArrangedSubview(copy); pill.addArrangedSubview(cancel)
        pill.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = EditorPalette.bar.cgColor
        pill.layer?.cornerRadius = 10
        pill.isHidden = true
        root.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -40),
        ])
        cutoutPill = pill
        let banner = NSTextField(labelWithString: cutoutMessage)
        banner.font = .systemFont(ofSize: 12, weight: .medium); banner.textColor = EditorPalette.text
        banner.alignment = .center; banner.wantsLayer = true
        banner.layer?.backgroundColor = EditorPalette.bar.cgColor; banner.layer?.cornerRadius = 9
        banner.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            banner.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 14),
            banner.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            banner.heightAnchor.constraint(equalToConstant: 32),
        ])
        cutoutBanner = banner; updateCutoutBanner()
    }

    private func runCutout(selection: CGRect, click: Bool) {
        guard let image = canvas.renderedImage else { return }
        cutoutRequestID += 1
        let requestID = cutoutRequestID
        cutoutMessage = "Detecting subject…"; updateCutoutBanner()
        let region = SubjectCutout.paddedRegion(selection, padding: 16, imageSize: CGSize(width: image.width, height: image.height))
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SubjectCutout.extract(from: image, selection: click ? selection : region, click: click)
            DispatchQueue.main.async {
                guard requestID == self.cutoutRequestID else { return }
                guard let result else {
                    self.cutoutMessage = "No object detected — try dragging a box around the subject"; self.updateCutoutBanner()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        guard requestID == self.cutoutRequestID else { return }
                        self.cutoutMessage = "Drag a box around an object or click it to cut out"; self.updateCutoutBanner()
                    }
                    return
                }
                self.pendingCutout = result.image
                self.canvas.cutoutPreview = self.highlight(mask: result.mask, size: CGSize(width: image.width, height: image.height))
                self.canvas.cutoutBox = result.bounds
                self.canvas.needsDisplay = true
                self.cutoutPill?.isHidden = false; self.updateCutoutBanner()
            }
        }
    }

    private func highlight(mask: CGImage, size: CGSize) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: h), mask: mask)
        ctx.setFillColor(CGColor(red: 0.30, green: 0.55, blue: 0.96, alpha: 0.55))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    @objc private func extractCutout() {
        guard let image = pendingCutout else { return }
        canvas.replaceBase(with: image)
        pendingCutout = nil
        cutoutPill?.isHidden = true
        updateCutoutBanner(); refreshChrome()
    }
    @objc private func copyCutoutAndClose() {
        guard let image = pendingCutout, let data = AnnotationRenderer.encodePNG(image) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        onCommitClip(data, "Cutout")
        FloatingToast.show("Copied cutout")
        window?.close()
    }
    @objc private func cancelCutout() {
        cutoutRequestID += 1
        pendingCutout = nil
        cutoutMessage = "Drag a box around an object or click it to cut out"
        canvas.clearCutoutPreview()
        cutoutPill?.isHidden = true; updateCutoutBanner()
    }


    // MARK: - OCR preview

    private func installOCRPanel(in root: NSView, topBar: NSView, bottomBar: NSView) {
        let panel = BarBackgroundView(color: EditorPalette.bar)
        panel.translatesAutoresizingMaskIntoConstraints = false; panel.isHidden = true
        let title = makeLabel(13, color: EditorPalette.text); title.stringValue = "Recognized Text"; title.font = .systemFont(ofSize: 13, weight: .semibold)
        let status = makeLabel(11, color: EditorPalette.text.withAlphaComponent(0.6)); status.stringValue = "Select any part to copy just that text."
        let scroll = NSScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = true; scroll.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1)
        scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.borderType = .noBorder
        scroll.wantsLayer = true; scroll.layer?.cornerRadius = 8
        let text = NSTextView()
        text.isEditable = true; text.isSelectable = true; text.isRichText = false; text.allowsUndo = true
        text.drawsBackground = false; text.font = .systemFont(ofSize: 13); text.textColor = EditorPalette.text
        text.insertionPointColor = EditorPalette.text; text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false; text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true; text.delegate = self
        scroll.documentView = text
        let selected = EditorBarButton(style: .labeled, title: "Copy Selected", target: self, action: #selector(copySelectedOCRText))
        let all = EditorBarButton(style: .primary, title: "Copy All", target: self, action: #selector(copyAllOCRText))
        let close = EditorBarButton(style: .labeled, title: "Close", target: self, action: #selector(closeOCRPanel))
        selected.toolTip = "Copy the highlighted text (Cmd+C)"; all.toolTip = "Copy all recognized text"; close.toolTip = "Close this panel (Esc)"
        let buttons = makeRow(spacing: 6)
        for view in [close, selected, all] as [NSView] { buttons.addArrangedSubview(view) }
        for view in [title, status, scroll, buttons] as [NSView] { panel.addSubview(view) }
        root.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topBar.bottomAnchor), panel.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            panel.trailingAnchor.constraint(equalTo: root.trailingAnchor), panel.widthAnchor.constraint(equalToConstant: 320),
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 14), title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            status.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4), status.leadingAnchor.constraint(equalTo: title.leadingAnchor), status.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10), scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12), buttons.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -12),
            buttons.leadingAnchor.constraint(greaterThanOrEqualTo: panel.leadingAnchor, constant: 12),
        ])
        ocrPanel = panel; ocrTextView = text; ocrCopySelectedButton = selected; ocrCopyAllButton = all; ocrStatusLabel = status
    }

    private func showOCRPanel(text: String?) {
        guard let panel = ocrPanel, let textView = ocrTextView, let root = window?.contentView else { return }
        ocrHasText = !(text ?? "").isEmpty
        textView.string = ocrHasText ? text! : "No text detected"
        textView.isEditable = ocrHasText; textView.textColor = ocrHasText ? EditorPalette.text : EditorPalette.text.withAlphaComponent(0.55)
        ocrStatusLabel?.stringValue = ocrHasText ? "Select any part to copy just that text." : "Try capturing an area with clearer text."
        ocrCopyAllButton?.isEnabled = ocrHasText
        if panel.isHidden {
            panel.isHidden = false
            canvasTrailing?.isActive = false
            canvasTrailing = canvas.trailingAnchor.constraint(equalTo: panel.leadingAnchor); canvasTrailing?.isActive = true
        }
        root.layoutSubtreeIfNeeded()
        updateOCRSelectionButtons()
        if ocrHasText { window?.makeFirstResponder(textView) }
    }

    @objc private func closeOCRPanel() {
        guard let panel = ocrPanel, !panel.isHidden, let root = window?.contentView else { return }
        ocrRequestID += 1
        panel.isHidden = true
        canvasTrailing?.isActive = false
        canvasTrailing = canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor); canvasTrailing?.isActive = true
        window?.makeFirstResponder(canvas)
    }

    private func updateOCRSelectionButtons() {
        ocrCopySelectedButton?.isEnabled = ocrHasText && (ocrTextView?.selectedRange().length ?? 0) > 0
    }

    public func textViewDidChangeSelection(_ notification: Notification) { if (notification.object as? NSTextView) === ocrTextView { updateOCRSelectionButtons() } }

    private func copyOCRString(_ string: String) {
        guard !string.isEmpty else { return }
        onOCRText(string)
    }

    @objc private func copySelectedOCRText() {
        guard ocrHasText, let textView = ocrTextView, let string = OCRPreviewCopy.selectedText(in: textView.string, range: textView.selectedRange()) else { return }
        copyOCRString(string)
    }

    @objc private func copyAllOCRText() {
        guard ocrHasText, let textView = ocrTextView else { return }
        copyOCRString(textView.string)
    }

    /// Cmd+C inside the OCR panel copies the selected recognized text and keeps the editor open.
    private func handleOCRCopyShortcut() -> Bool {
        guard ocrPanelVisible, let textView = ocrTextView, window?.firstResponder === textView, textView.selectedRange().length > 0 else { return false }
        copySelectedOCRText(); return true
    }

    /// ⌘C: copies selected text while editing, otherwise copies the image (or pending cutout) and closes.
    private func performCopyShortcut() -> Bool {
        if handleOCRCopyShortcut() { return true }
        let action = EditorCopyCommand.action(isEditingText: canvas.isEditingText, selectedTextLength: canvas.selectedTextLength, hasCutout: pendingCutout != nil)
        if action == .copySelectedText { return false }
        if canvas.isEditingText { canvas.commitText(cancel: false) }
        copyImage()
        return true
    }
    @objc private func copyImage() {
        if pendingCutout != nil { copyCutoutAndClose(); return }
        guard let image = rendered(), let data = AnnotationRenderer.encodePNG(image) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setData(data, forType: .png); onCommitClip(data, window?.title ?? "Screenshot"); FloatingToast.show("Copied")
        window?.close()
    }
    @objc private func ocr() {
        guard let image = canvas.imageForOCR() else { return }
        ocrRequestID += 1; let requestID = ocrRequestID
        showOCRPanel(text: nil); ocrTextView?.string = "Recognizing text…"; ocrStatusLabel?.stringValue = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let text = OCRService().recognizeTextOrQR(in: image)
            DispatchQueue.main.async { guard requestID == self.ocrRequestID, self.ocrPanelVisible else { return }; self.showOCRPanel(text: text) }
        }
    }
    @objc private func saveImage() {
        guard let image = rendered(), let data = AnnotationRenderer.encodePNG(image) else { return }
        let config = settings(), filename = FilenameTemplateFormatter.format(template: config.filenameTemplate, date: Date())
        if !config.saveFolderPath.isEmpty, FileManager.default.isWritableFile(atPath: config.saveFolderPath) {
            do { try data.write(to: URL(fileURLWithPath: config.saveFolderPath).appendingPathComponent(filename), options: .withoutOverwriting); FloatingToast.show("Saved \(filename)"); return } catch { NSLog("Clipdeck save: %@", error.localizedDescription) }
        }
        let panel = NSSavePanel(); panel.nameFieldStringValue = filename; panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window!) { response in if response == .OK, let url = panel.url { do { try data.write(to: url); FloatingToast.show("Saved \(url.lastPathComponent)") } catch { FloatingToast.show("Could not save image") } } }
    }
    private func escape() {
        switch EditorEscapeCommand.action(isEditingText: canvas.isEditingText, hasCutout: pendingCutout != nil, ocrPreviewVisible: ocrPanelVisible) {
        case .cancelText: canvas.commitText(cancel: true); window?.makeFirstResponder(canvas)
        case .cancelCutout: cancelCutout()
        case .closeOCRPreview: closeOCRPanel()
        case .closeWindow: window?.close()
        }
    }
    private func handleKeyUp(_ event: NSEvent) -> Bool {
        if event.keyCode == 49 && canvas.temporaryPan { canvas.temporaryPan = false; refreshChrome(); return true }
        return false
    }
    private func handle(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { escape(); return true }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? "", command = event.modifierFlags.contains(.command)
        let flags = event.modifierFlags
        if EditorCopyCommand.isCopyShortcut(keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers, command: command, shift: flags.contains(.shift), option: flags.contains(.option), control: flags.contains(.control)) {
            return performCopyShortcut()
        }
        if canvas.isEditingText || window?.firstResponder is NSTextView || window?.firstResponder is NSTextField { return false }
        if event.keyCode == 49 && !command && canvas.tool != .text { if !event.isARepeat { canvas.temporaryPan = true }; return true }
        defer { refreshChrome() }
        if command {
            switch key { case "z": if event.modifierFlags.contains(.shift) { redo() } else { undo() }; case "e": ocr(); case "s": saveImage(); case "+", "=": canvas.zoom = (canvas.zoom ?? 1)*1.25; case "-": canvas.zoom = (canvas.zoom ?? 1)/1.25; case "0": canvas.zoom = 1; case "1": canvas.zoom = nil; default: return false }; return true
        }
        if event.keyCode == 36, pendingCutout != nil { extractCutout(); return true }
        if event.keyCode == 36, let crop = canvas.crop, !crop.isEmpty { canvas.applySelectedCrop(); return true }
        if event.keyCode == 51 || event.keyCode == 117 { if let selected = canvas.selected { canvas.document.removeAnnotation(selected); canvas.selected = nil; canvas.needsDisplay = true }; return true }
        if event.keyCode == 48 { canvas.sampleMouse(); return true }
        let shortcuts: [String: AnnotationTool] = ["g": .mosaicBrush, "k": .cutout, "v": .select, "a": .arrow, "l": .line, "r": .rectangle, "o": .ellipse, "p": .pen, "h": .pan, "s": .spotlight, "m": .pixelate, "b": .blur, "x": .erase, "t": .text, "n": .counter, "1": .counter, "c": .crop, "u": .ruler, "i": .eyedropper]
        if event.keyCode == 9 { setTool(.select); return true }
        if event.keyCode == 4 { setTool(.pan); return true }
        if let tool = shortcuts[key] { setTool(tool); return true }; return false
    }
}
