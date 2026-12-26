import AppKit
import ClipdeckCore

private final class EditorWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) { if keyHandler?(event) != true { super.keyDown(with: event) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { keyHandler?(event) == true || super.performKeyEquivalent(with: event) }
}

final class AnnotationCanvasView: NSView, NSTextFieldDelegate {
    let image: CGImage
    var document: AnnotationDocument { didSet { renderedImage = AnnotationRenderer.render(baseImage: image, document: document); needsDisplay = true } }
    private(set) var renderedImage: CGImage?
    var onColorChange: (() -> Void)?
    var tool: AnnotationTool = .arrow
    var color: AnnotationColor = .red { didSet { onColorChange?() } }
    var stroke: CGFloat = 3
    var zoom: CGFloat? = nil { didSet { needsDisplay = true } }
    var selected: UUID?
    var crop: CGRect?
    private var start: CGPoint?
    private var current: CGPoint?
    private var points: [CGPoint] = []
    private var textOrigin: CGPoint?
    private var textField: NSTextField?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(image: CGImage) { self.image = image; document = AnnotationDocument(canvasSize: CGSize(width: image.width, height: image.height)); renderedImage = image; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    private var imageRect: CGRect {
        guard let renderedImage else { return .zero }
        let size = CGSize(width: renderedImage.width, height: renderedImage.height)
        let scale = zoom ?? min(bounds.width / size.width, bounds.height / size.height)
        return CGRect(x: (bounds.width-size.width*scale)/2, y: (bounds.height-size.height*scale)/2, width: size.width*scale, height: size.height*scale)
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
        var displayed = renderedImage
        if let a = activeItem() {
            var preview = document; preview.addAnnotation(a)
            displayed = AnnotationRenderer.render(baseImage: image, document: preview)
        }
        if let displayed { NSImage(cgImage: displayed, size: NSSize(width: displayed.width, height: displayed.height)).draw(in: imageRect) }
        if let crop {
            let a = viewPoint(crop.origin), b = viewPoint(CGPoint(x: crop.maxX, y: crop.maxY))
            NSColor.systemYellow.setStroke(); let path = NSBezierPath(rect: NSRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y)); path.lineWidth = 2; path.stroke()
        }
    }
    private func activeItem() -> AnnotationItem? {
        guard let start, let current else { return nil }
        let rect = CGRect(x: start.x, y: start.y, width: current.x-start.x, height: current.y-start.y).standardized
        let kind: AnnotationKind
        switch tool {
        case .arrow: kind = .arrow(start: start, end: current)
        case .line: kind = .line(start: start, end: current)
        case .rectangle: kind = .rectangle(rect: rect, cornerRadius: 0)
        case .ellipse: kind = .ellipse(rect: rect)
        case .pen: kind = .pen(points: points)
        case .highlighter: kind = .highlighter(points: points)
        case .spotlight: kind = .spotlight(rect: rect)
        case .pixelate: kind = .pixelate(rect: rect, scale: 12)
        case .blur: kind = .blur(rect: rect, radius: 10)
        case .erase: kind = .erase(rect: rect, fillColor: .white)
        case .ruler: kind = .ruler(start: start, end: current)
        default: return nil
        }
        return AnnotationItem(kind: kind, color: color, strokeWidth: stroke)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil); guard imageRect.contains(location) else { return }
        let renderedPoint = pixel(location)
        let p = tool == .crop ? renderedPoint : documentPoint(renderedPoint)
        switch tool {
        case .select: selected = document.hitTest(point: p)
        case .eyedropper: sample(renderedPoint)
        case .counter: document.addAnnotation(AnnotationItem(kind: .counter(center: p, number: document.nextCounterNumber), color: color, strokeWidth: stroke))
        case .text:
            textField?.removeFromSuperview(); let field = NSTextField(frame: NSRect(x: location.x, y: location.y, width: 180, height: 24)); field.delegate = self; addSubview(field); textField = field; textOrigin = p; window?.makeFirstResponder(field)
        default: start = p; current = p; points = [p]; if tool == .crop { crop = nil }
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }; let renderedPoint = pixel(convert(event.locationInWindow, from: nil)); let p = tool == .crop ? renderedPoint : documentPoint(renderedPoint); current = p; points.append(p)
        if tool == .crop { crop = CGRect(x: start.x, y: start.y, width: p.x-start.x, height: p.y-start.y).standardized }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { if let item = activeItem() { document.addAnnotation(item) }; start = nil; current = nil; points = []; needsDisplay = true }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = textField, let origin = textOrigin else { return }
        if !field.stringValue.isEmpty { document.addAnnotation(AnnotationItem(kind: .text(origin: origin, text: field.stringValue, fontSize: 24, hasBackground: false), color: color, strokeWidth: stroke)) }
        field.removeFromSuperview(); textField = nil; textOrigin = nil; needsDisplay = true
    }
    func sample(_ point: CGPoint) {
        if let rendered = renderedImage, let value = AnnotationRenderer.sampleColor(in: rendered, at: point) {
            color = value; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value.hexString, forType: .string); FloatingToast.show("Copied \(value.hexString)")
        }
    }
    func sampleMouse() { sample(pixel(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))) }
}

public final class AnnotationEditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [AnnotationEditorWindowController] = []
    private var toolButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private let canvas: AnnotationCanvasView
    private let settings: () -> ScreenshotSettings
    private let onCommitClip: (Data, String) -> Void
    private let onOCRText: (String) -> Void
    public static func show(image: CGImage, title: String? = nil, settings: @escaping () -> ScreenshotSettings, onCommitClip: @escaping (Data, String) -> Void, onOCRText: @escaping (String) -> Void) {
        let controller = AnnotationEditorWindowController(image: image, title: title, settings: settings, onCommitClip: onCommitClip, onOCRText: onOCRText)
        open.append(controller); controller.showWindow(nil); NSApp.activate(ignoringOtherApps: true); controller.window?.makeKeyAndOrderFront(nil)
    }
    private init(image: CGImage, title: String?, settings: @escaping () -> ScreenshotSettings, onCommitClip: @escaping (Data, String) -> Void, onOCRText: @escaping (String) -> Void) {
        canvas = AnnotationCanvasView(image: image); self.settings = settings; self.onCommitClip = onCommitClip; self.onOCRText = onOCRText
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title ?? "Annotate Screenshot"; window.level = .floating; window.appearance = NSAppearance(named: .darkAqua); window.center()
        super.init(window: window); window.delegate = self; window.keyHandler = { [weak self] in self?.handle($0) ?? false }; buildUI()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    public func windowWillClose(_ notification: Notification) { Self.open.removeAll { $0 === self } }
    private func buildUI() {
        guard let root = window?.contentView else { return }
        let stack = NSStackView(); stack.orientation = .vertical; stack.spacing = 4; stack.translatesAutoresizingMaskIntoConstraints = false
        let tools = NSStackView(); tools.orientation = .horizontal; tools.spacing = 3
        let symbols = ["cursorarrow", "arrow.up.right", "line.diagonal", "rectangle", "circle", "pencil.tip", "highlighter", "viewfinder", "square.grid.3x3", "drop", "eraser", "textformat", "number.circle", "crop", "ruler", "eyedropper"]
        for (index, tool) in AnnotationTool.allCases.enumerated() {
            let button = NSButton(image: NSImage(systemSymbolName: symbols[index], accessibilityDescription: tool.displayName) ?? NSImage(), target: self, action: #selector(selectTool(_:)))
            button.tag = index; button.toolTip = "\(tool.displayName) (\(tool.shortcutHint))"; button.bezelStyle = .texturedRounded; tools.addArrangedSubview(button); toolButtons.append(button)
        }
        let actions = NSStackView(); actions.orientation = .horizontal; actions.spacing = 4
        for (index, color) in AnnotationColor.palette.enumerated() {
            let button = NSButton(title: "●", target: self, action: #selector(selectColor(_:))); button.tag = index; button.contentTintColor = NSColor(red: color.r, green: color.g, blue: color.b, alpha: color.a); button.toolTip = color.hexString; actions.addArrangedSubview(button); colorButtons.append(button)
        }
        let width = NSSegmentedControl(labels: ["Thin", "Medium", "Thick"], trackingMode: .selectOne, target: self, action: #selector(widthChanged(_:))); width.selectedSegment = 1; actions.addArrangedSubview(width)
        for (title, selector) in [("Backdrop", #selector(backdrop)), ("Rotate", #selector(rotateImage)), ("Undo", #selector(undo)), ("Redo", #selector(redo)), ("OCR", #selector(ocr)), ("Pin", #selector(pin)), ("Copy", #selector(copyImage)), ("Save", #selector(saveImage))] { actions.addArrangedSubview(NSButton(title: title, target: self, action: selector)) }
        stack.addArrangedSubview(tools); stack.addArrangedSubview(actions); stack.addArrangedSubview(canvas); root.addSubview(stack)
        canvas.onColorChange = { [weak self] in self?.updateSelectionHighlights() }; updateSelectionHighlights()
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8), stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8), canvas.widthAnchor.constraint(equalTo: stack.widthAnchor)])
    }
    private func updateSelectionHighlights() {
        for (index, button) in toolButtons.enumerated() { button.wantsLayer = true; button.layer?.cornerRadius = 5; button.layer?.backgroundColor = (AnnotationTool.allCases[index] == canvas.tool ? NSColor.controlAccentColor.withAlphaComponent(0.65) : NSColor.clear).cgColor }
        for (index, button) in colorButtons.enumerated() { button.wantsLayer = true; button.layer?.cornerRadius = 5; button.layer?.borderWidth = AnnotationColor.palette[index] == canvas.color ? 2 : 0; button.layer?.borderColor = NSColor.controlAccentColor.cgColor }
    }
    private func setTool(_ tool: AnnotationTool) { canvas.tool = tool; updateSelectionHighlights() }
    @objc private func selectTool(_ sender: NSButton) { setTool(AnnotationTool.allCases[sender.tag]) }
    @objc private func selectColor(_ sender: NSButton) { canvas.color = AnnotationColor.palette[sender.tag] }
    @objc private func widthChanged(_ sender: NSSegmentedControl) { canvas.stroke = [CGFloat(1), 3, 7][sender.selectedSegment] }
    @objc private func backdrop() { var b = canvas.document.backdrop; if !b.enabled { b.enabled = true } else if let i = BackdropPreset.allCases.firstIndex(of: b.preset), i+1 < BackdropPreset.allCases.count { b.preset = BackdropPreset.allCases[i+1] } else { b.enabled = false }; canvas.document.setBackdrop(b); canvas.needsDisplay = true }
    @objc private func rotateImage() { canvas.document.rotateClockwise(); canvas.needsDisplay = true }
    @objc private func undo() { canvas.document.undo(); canvas.needsDisplay = true }
    @objc private func redo() { canvas.document.redo(); canvas.needsDisplay = true }
    private func rendered() -> CGImage? { canvas.renderedImage }
    @objc private func pin() { if let image = rendered() { PinnedImageWindowController.show(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))) } }
    @objc private func copyImage() { guard let image = rendered(), let data = AnnotationRenderer.encodePNG(image) else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setData(data, forType: .png); onCommitClip(data, window?.title ?? "Screenshot"); FloatingToast.show("Copied") }
    @objc private func ocr() { guard let image = canvas.imageForOCR() else { return }; DispatchQueue.global(qos: .userInitiated).async { let text = OCRService().recognizeTextOrQR(in: image); DispatchQueue.main.async { if let text, !text.isEmpty { self.onOCRText(text) } else { FloatingToast.show("No text detected") } } } }
    @objc private func saveImage() {
        guard let image = rendered(), let data = AnnotationRenderer.encodePNG(image) else { return }
        let config = settings(), filename = FilenameTemplateFormatter.format(template: config.filenameTemplate, date: Date())
        if !config.saveFolderPath.isEmpty, FileManager.default.isWritableFile(atPath: config.saveFolderPath) {
            do { try data.write(to: URL(fileURLWithPath: config.saveFolderPath).appendingPathComponent(filename), options: .withoutOverwriting); FloatingToast.show("Saved \(filename)"); return } catch { NSLog("Clipdeck save: %@", error.localizedDescription) }
        }
        let panel = NSSavePanel(); panel.nameFieldStringValue = filename; panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window!) { response in if response == .OK, let url = panel.url { do { try data.write(to: url); FloatingToast.show("Saved \(url.lastPathComponent)") } catch { FloatingToast.show("Could not save image") } } }
    }
    private func handle(_ event: NSEvent) -> Bool {
        if window?.firstResponder is NSTextView { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? "", command = event.modifierFlags.contains(.command)
        if command {
            switch key { case "z": if event.modifierFlags.contains(.shift) { redo() } else { undo() }; case "e": ocr(); case "c": copyImage(); case "s": saveImage(); case "+", "=": canvas.zoom = (canvas.zoom ?? 1)*1.25; case "-": canvas.zoom = (canvas.zoom ?? 1)/1.25; case "0": canvas.zoom = 1; case "1": canvas.zoom = nil; default: return false }; return true
        }
        if event.keyCode == 53 { canvas.crop = nil; canvas.needsDisplay = true; return true }
        if event.keyCode == 36, let crop = canvas.crop, !crop.isEmpty { canvas.applySelectedCrop(); return true }
        if event.keyCode == 51 || event.keyCode == 117 { if let selected = canvas.selected { canvas.document.removeAnnotation(selected); canvas.selected = nil; canvas.needsDisplay = true }; return true }
        if event.keyCode == 48 { canvas.sampleMouse(); return true }
        let shortcuts: [String: AnnotationTool] = ["v": .select, "a": .arrow, "l": .line, "r": .rectangle, "o": .ellipse, "p": .pen, "h": .highlighter, "s": .spotlight, "m": .pixelate, "b": .blur, "x": .erase, "t": .text, "n": .counter, "1": .counter, "c": .crop, "u": .ruler, "i": .eyedropper]
        if let tool = shortcuts[key] { setTool(tool); return true }; return false
    }
}
