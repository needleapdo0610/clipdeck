import CoreGraphics
import CoreText
import Foundation

public enum AnnotationTool: String, CaseIterable, Codable, Sendable {
    /// Tool selected when the annotation editor opens.
    public static let editorDefault: AnnotationTool = .select
    case select, pan, arrow, line, rectangle, ellipse, pen, highlighter, spotlight, pixelate, blur, erase, text, counter, crop, ruler, eyedropper, mosaicBrush, cutout
    public var displayName: String {
        switch self {
        case .pixelate: return "Mosaic"
        case .counter: return "Step"
        case .mosaicBrush: return "Brush Mosaic"
        case .cutout: return "Smart Cutout"
        default: return rawValue.capitalized
        }
    }
    public var shortcutHint: String {
        switch self {
        case .select: return "V"; case .pan: return "H"; case .arrow: return "A"; case .line: return "L"; case .rectangle: return "R"
        case .ellipse: return "O"; case .pen: return "P"; case .highlighter: return ""; case .spotlight: return "S"
        case .pixelate: return "M"; case .blur: return "B"; case .erase: return "X"; case .text: return "T"
        case .counter: return "N"; case .crop: return "C"; case .ruler: return "U"; case .eyedropper: return "I"
        case .mosaicBrush: return "G"; case .cutout: return "K"
        }
    }
    public var usageHint: String {
        switch self {
        case .select: return "Click an annotation to select, move, or resize it"
        case .pan: return "Drag to pan the image"
        case .arrow: return "Drag to draw an arrow"
        case .line: return "Drag to draw a line"
        case .rectangle: return "Drag to draw a rectangle"
        case .ellipse: return "Drag to draw an ellipse"
        case .pen: return "Drag to draw freehand"
        case .highlighter: return "Drag to highlight"
        case .text: return "Click to add text"
        case .counter: return "Click to place the next step number"
        case .pixelate: return "Drag to pixelate sensitive area"
        case .blur: return "Drag to blur sensitive area"
        case .erase: return "Drag to erase like a brush"
        case .spotlight: return "Drag to spotlight an area"
        case .crop: return "Drag handles inward to crop, outward to add background. Return to apply"
        case .ruler: return "Drag to measure pixels"
        case .eyedropper: return "Click to copy a color"
        case .mosaicBrush: return "Drag to paint mosaic over an area"
        case .cutout: return "Drag around or click an object to extract"
        }
    }
}

/// Ignores accidental clicks for tools that are drawn by dragging.
public enum AnnotationDragThreshold {
    public static let minimumPoints: CGFloat = 4
    public static func isDrag(from start: CGPoint, to end: CGPoint, minimum: CGFloat = minimumPoints) -> Bool {
        hypot(end.x - start.x, end.y - start.y) >= minimum
    }
    public static func requiresDrag(_ tool: AnnotationTool) -> Bool {
        switch tool {
        case .arrow, .line, .rectangle, .ellipse, .pixelate, .blur, .spotlight: return true
        default: return false
        }
    }
}

public struct AnnotationColor: Codable, Equatable, Sendable {
    public var r: Double; public var g: Double; public var b: Double; public var a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = min(1, max(0, r)); self.g = min(1, max(0, g)); self.b = min(1, max(0, b)); self.a = min(1, max(0, a))
    }
    public var hexString: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    public var rgbString: String { "rgb(\(Int((r * 255).rounded())), \(Int((g * 255).rounded())), \(Int((b * 255).rounded())))" }
    public static let red = AnnotationColor(r: 1, g: 0.23, b: 0.19)
    public static let orange = AnnotationColor(r: 1, g: 0.58, b: 0)
    public static let yellow = AnnotationColor(r: 1, g: 0.8, b: 0)
    public static let green = AnnotationColor(r: 0.2, g: 0.78, b: 0.35)
    public static let cyan = AnnotationColor(r: 0.2, g: 0.78, b: 0.9)
    public static let blue = AnnotationColor(r: 0, g: 0.48, b: 1)
    public static let purple = AnnotationColor(r: 0.69, g: 0.32, b: 0.87)
    public static let white = AnnotationColor(r: 1, g: 1, b: 1)
    public static let black = AnnotationColor(r: 0, g: 0, b: 0)
    public static let palette: [AnnotationColor] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .white, .black]
    var cgColor: CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
}

public enum AnnotationKind: Equatable, Codable, Sendable {
    case arrow(start: CGPoint, end: CGPoint), line(start: CGPoint, end: CGPoint)
    case rectangle(rect: CGRect, cornerRadius: CGFloat), ellipse(rect: CGRect)
    case pen(points: [CGPoint]), highlighter(points: [CGPoint]), spotlight(rect: CGRect)
    case pixelate(rect: CGRect, scale: CGFloat), blur(rect: CGRect, radius: CGFloat)
    case erase(rect: CGRect, fillColor: AnnotationColor)
    case eraserStroke(points: [CGPoint], fillColor: AnnotationColor)
    case mosaicBrush(points: [CGPoint], scale: CGFloat)
    case text(origin: CGPoint, text: String, fontSize: CGFloat, hasBackground: Bool)
    case counter(center: CGPoint, number: Int), ruler(start: CGPoint, end: CGPoint)
}
public struct AnnotationItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID; public var kind: AnnotationKind; public var color: AnnotationColor; public var strokeWidth: CGFloat
    public init(id: UUID = UUID(), kind: AnnotationKind, color: AnnotationColor = .red, strokeWidth: CGFloat = 3) {
        self.id = id; self.kind = kind; self.color = color; self.strokeWidth = strokeWidth
    }
}
public enum BackdropPreset: String, CaseIterable, Codable, Sendable { case nordFrost, sunset, ocean, midnight, slate, cleanWhite }
public struct BackdropConfig: Equatable, Codable, Sendable {
    public var enabled: Bool; public var padding: CGFloat; public var cornerRadius: CGFloat; public var shadowRadius: CGFloat; public var preset: BackdropPreset
    public init(enabled: Bool = false, padding: CGFloat = 40, cornerRadius: CGFloat = 12, shadowRadius: CGFloat = 12, preset: BackdropPreset = .nordFrost) {
        self.enabled = enabled; self.padding = padding; self.cornerRadius = cornerRadius; self.shadowRadius = shadowRadius; self.preset = preset
    }
}
public struct AnnotationDocument: Equatable, Sendable {
    private struct State: Equatable, Sendable {
        var canvasSize: CGSize; var annotations: [AnnotationItem]; var cropRect: CGRect?; var rotationSteps: Int; var backdrop: BackdropConfig; var baseIndex: Int; var canvasFill: CanvasFillStyle; var windowFrame: Bool
    }
    private var state: State
    private var undoStack: [State] = []; private var redoStack: [State] = []
    public var canvasSize: CGSize { state.canvasSize }
    public var annotations: [AnnotationItem] { state.annotations }
    public var cropRect: CGRect? { state.cropRect }
    public var rotationSteps: Int { state.rotationSteps }
    public var backdrop: BackdropConfig { state.backdrop }
    public var baseIndex: Int { state.baseIndex }
    public var canvasFill: CanvasFillStyle { state.canvasFill }
    public var windowFrame: Bool { state.windowFrame }
    public var canUndo: Bool { !undoStack.isEmpty }; public var canRedo: Bool { !redoStack.isEmpty }
    public var nextCounterNumber: Int { (annotations.compactMap { item -> Int? in if case let .counter(_, number) = item.kind { return number }; return nil }.max() ?? 0) + 1 }
    public init(canvasSize: CGSize, annotations: [AnnotationItem] = [], cropRect: CGRect? = nil, rotationSteps: Int = 0, backdrop: BackdropConfig = .init()) {
        state = State(canvasSize: canvasSize, annotations: annotations, cropRect: cropRect, rotationSteps: (rotationSteps % 4 + 4) % 4, backdrop: backdrop, baseIndex: 0, canvasFill: .rustStone, windowFrame: false)
    }
    private mutating func change(_ body: (inout State) -> Void) {
        let old = state; body(&state)
        if state != old { undoStack.append(old); redoStack.removeAll() }
    }
    public mutating func undo() { guard let previous = undoStack.popLast() else { return }; redoStack.append(state); state = previous }
    public mutating func redo() { guard let next = redoStack.popLast() else { return }; undoStack.append(state); state = next }
    public mutating func addAnnotation(_ item: AnnotationItem) { change { $0.annotations.append(item) } }
    public mutating func updateAnnotation(_ item: AnnotationItem) { change { state in if let index = state.annotations.firstIndex(where: { $0.id == item.id }) { state.annotations[index] = item } } }
    public mutating func removeAnnotation(_ id: UUID) { change { $0.annotations.removeAll { $0.id == id } } }
    public mutating func clearAll() { change { $0.annotations.removeAll() } }
    public mutating func setCropRect(_ rect: CGRect?) { change { $0.cropRect = rect?.standardized } }
    public mutating func applyCrop(_ rect: CGRect) { setCropRect(rect) }
    public mutating func rotateClockwise() { change { $0.rotationSteps = ($0.rotationSteps + 1) % 4 } }
    public mutating func rotateCounterclockwise() { change { $0.rotationSteps = ($0.rotationSteps + 3) % 4 } }
    public mutating func setBackdrop(_ backdrop: BackdropConfig) { change { $0.backdrop = backdrop } }
    public mutating func setCanvasFill(_ fill: CanvasFillStyle) { change { $0.canvasFill = fill } }
    public mutating func setWindowFrame(_ enabled: Bool) { change { $0.windowFrame = enabled } }
    /// The visible canvas in base-image pixels. May extend outside the base image.
    public var canvasRect: CGRect {
        let base = CGRect(origin: .zero, size: canvasSize)
        guard let crop = cropRect?.standardized, !crop.isEmpty else { return base }
        return crop
    }
    /// Swaps in a replacement base image (tracked by index) and clears edits baked into it.
    public mutating func replaceBase(index: Int, canvasSize: CGSize) {
        change {
            $0.baseIndex = index
            $0.canvasSize = canvasSize
            $0.annotations.removeAll()
            $0.cropRect = nil
            $0.rotationSteps = 0
            $0.backdrop = BackdropConfig()
        }
    }
    public func hitTest(point: CGPoint, tolerance: CGFloat = 5) -> UUID? {
        func lineHit(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat) -> Bool {
            let dx = b.x-a.x, dy = b.y-a.y, length = dx*dx+dy*dy
            let t = length == 0 ? 0 : max(0, min(1, ((point.x-a.x)*dx+(point.y-a.y)*dy)/length))
            return hypot(point.x-a.x-t*dx, point.y-a.y-t*dy) <= tolerance
        }
        return annotations.reversed().first { item in
            let t = tolerance + item.strokeWidth / 2
            switch item.kind {
            case let .arrow(a,b), let .line(a,b), let .ruler(a,b): return lineHit(a,b,t)
            case let .pen(points), let .highlighter(points), let .eraserStroke(points, _), let .mosaicBrush(points, _): return zip(points, points.dropFirst()).contains { lineHit($0, $1, t) } || (points.count == 1 && lineHit(points[0], points[0], t))
            case let .rectangle(rect,_), let .ellipse(rect), let .spotlight(rect), let .pixelate(rect,_), let .blur(rect,_), let .erase(rect,_): return rect.standardized.insetBy(dx: -t, dy: -t).contains(point)
            case let .counter(center,_): return hypot(point.x-center.x, point.y-center.y) <= max(12, item.strokeWidth * 4) + tolerance
            case .text: return AnnotationGeometry.bounds(of: item).insetBy(dx: -t, dy: -t).contains(point)
            }
        }?.id
    }
}
public struct PixelMeasurement: Equatable, Sendable { public let dx: CGFloat; public let dy: CGFloat; public let distance: CGFloat; public let label: String }
public enum PixelRuler {
    public static func measure(from: CGPoint, to: CGPoint, scaleFactor: CGFloat = 1) -> PixelMeasurement {
        let dx = (to.x-from.x)*scaleFactor, dy = (to.y-from.y)*scaleFactor, distance = hypot(dx,dy)
        return PixelMeasurement(dx: dx, dy: dy, distance: distance, label: String(format: "%.1f px", Double(distance)))
    }
}

/// Brush sizes for the paint-style tools, keyed by the Thin/Medium/Thick stroke choice.
public enum AnnotationBrush {
    /// Stroke widths in image pixels, thin to thick.
    public static let strokePresets: [CGFloat] = [2, 4, 6, 9, 13]
    /// Mosaic block sizes in image pixels, fine to coarse.
    public static let mosaicPresets: [CGFloat] = [6, 10, 16, 24, 36]
    public static let defaultStroke: CGFloat = 4
    public static let defaultMosaicBlock: CGFloat = 16

    private static func level(_ stroke: CGFloat) -> Int {
        var best = 0
        for (i, preset) in strokePresets.enumerated() where abs(preset - stroke) < abs(strokePresets[best] - stroke) { best = i }
        return best
    }
    public static func eraserWidth(forStroke stroke: CGFloat) -> CGFloat { [12, 18, 26, 36, 48][level(stroke)] }
    public static func mosaicWidth(forStroke stroke: CGFloat) -> CGFloat { [14, 20, 28, 38, 52][level(stroke)] }
    public static func textSize(forStroke stroke: CGFloat) -> CGFloat { [16, 22, 30, 40, 54][level(stroke)] }
}

/// Decides what Command-C does inside the annotation editor.
public enum EditorCopyAction: Equatable, Sendable {
    case copySelectedText
    case copyImageAndClose
    case copyCutoutAndClose
}

public enum EditorCopyCommand {
    /// Matches ⌘C by physical key code too, because Zhuyin/Pinyin input sources report characters such as "ㄏ" instead of "c".
    public static func isCopyShortcut(keyCode: UInt16, charactersIgnoringModifiers: String?, command: Bool, shift: Bool = false, option: Bool = false, control: Bool = false) -> Bool {
        guard command, !shift, !option, !control else { return false }
        return keyCode == 8 || charactersIgnoringModifiers?.lowercased() == "c"
    }

    public static func action(isEditingText: Bool, selectedTextLength: Int, hasCutout: Bool) -> EditorCopyAction {
        if isEditingText && selectedTextLength > 0 { return .copySelectedText }
        return hasCutout ? .copyCutoutAndClose : .copyImageAndClose
    }
}

public enum EditorEscapeAction: Equatable { case cancelText, cancelCutout, closeOCRPreview, closeWindow }
public enum EditorEscapeCommand {
    public static func action(isEditingText: Bool, hasCutout: Bool, ocrPreviewVisible: Bool = false) -> EditorEscapeAction {
        if isEditingText { return .cancelText }
        if hasCutout { return .cancelCutout }
        return ocrPreviewVisible ? .closeOCRPreview : .closeWindow
    }
}

public enum OCRPreviewCopy {
    /// Returns the selected substring, or nil when the range is empty or out of bounds.
    public static func selectedText(in text: String, range: NSRange) -> String? {
        guard range.length > 0, range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        let selected = String(text[swiftRange])
        return selected.isEmpty ? nil : selected
    }
}

public enum AnnotationPan {
    public static func clamp(_ offset: CGPoint, imageSize: CGSize, viewSize: CGSize) -> CGPoint {
        let x = max(0, (imageSize.width - viewSize.width) / 2)
        let y = max(0, (imageSize.height - viewSize.height) / 2)
        return CGPoint(x: min(x, max(-x, offset.x)), y: min(y, max(-y, offset.y)))
    }
}

public enum AnnotationHandle: CaseIterable { case start, end, bottomLeft, bottomRight, topLeft, topRight }

public enum AnnotationGeometry {
    public static func bounds(of item: AnnotationItem) -> CGRect {
        func pointsBounds(_ points: [CGPoint]) -> CGRect {
            guard let first = points.first else { return .zero }
            return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
        switch item.kind {
        case let .arrow(a,b), let .line(a,b), let .ruler(a,b): return CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
        case let .rectangle(r,_), let .ellipse(r), let .spotlight(r), let .pixelate(r,_), let .blur(r,_), let .erase(r,_): return r.standardized
        case let .pen(p), let .highlighter(p), let .eraserStroke(p,_), let .mosaicBrush(p,_): return pointsBounds(p).insetBy(dx: -item.strokeWidth/2, dy: -item.strokeWidth/2)
        case let .text(origin,text,size,background):
            let font = CTFontCreateWithName("Helvetica" as CFString, max(1, size), nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            let b = CTLineGetBoundsWithOptions(line, [])
            let rect = CGRect(x: origin.x + b.minX, y: origin.y + b.minY, width: max(1, b.width), height: max(1, b.height))
            return background ? rect.insetBy(dx: -5, dy: -4) : rect
        case let .counter(center,_): let r = max(12, item.strokeWidth*4); return CGRect(x: center.x-r, y: center.y-r, width: r*2, height: r*2)
        }
    }
    public static func handles(of item: AnnotationItem) -> [(AnnotationHandle, CGPoint)] {
        switch item.kind {
        case let .arrow(a,b), let .line(a,b), let .ruler(a,b): return [(.start,a), (.end,b)]
        default:
            let r = bounds(of: item)
            return [(.bottomLeft, CGPoint(x:r.minX,y:r.minY)), (.bottomRight, CGPoint(x:r.maxX,y:r.minY)), (.topLeft, CGPoint(x:r.minX,y:r.maxY)), (.topRight, CGPoint(x:r.maxX,y:r.maxY))]
        }
    }
    public static func hitHandle(of item: AnnotationItem, point: CGPoint, tolerance: CGFloat) -> AnnotationHandle? {
        handles(of: item).first { hypot($0.1.x-point.x, $0.1.y-point.y) <= tolerance }?.0
    }
    public static func translated(_ item: AnnotationItem, by delta: CGPoint) -> AnnotationItem {
        transform(item, point: { CGPoint(x: $0.x+delta.x, y: $0.y+delta.y) }, scale: 1)
    }
    public static func resized(_ item: AnnotationItem, handle: AnnotationHandle, to point: CGPoint) -> AnnotationItem {
        var result = item
        switch item.kind {
        case let .arrow(a,b): result.kind = .arrow(start: handle == .start ? point : a, end: handle == .end ? point : b); return result
        case let .line(a,b): result.kind = .line(start: handle == .start ? point : a, end: handle == .end ? point : b); return result
        case let .ruler(a,b): result.kind = .ruler(start: handle == .start ? point : a, end: handle == .end ? point : b); return result
        default: break
        }
        let r = bounds(of: item)
        let opposite: CGPoint
        switch handle {
        case .bottomLeft: opposite = CGPoint(x:r.maxX,y:r.maxY)
        case .bottomRight: opposite = CGPoint(x:r.minX,y:r.maxY)
        case .topLeft: opposite = CGPoint(x:r.maxX,y:r.minY)
        case .topRight: opposite = CGPoint(x:r.minX,y:r.minY)
        default: return item
        }
        let xSign: CGFloat = (handle == .bottomLeft || handle == .topLeft) ? -1 : 1
        let ySign: CGFloat = (handle == .bottomLeft || handle == .bottomRight) ? -1 : 1
        let xScale = max(0.05, (point.x-opposite.x)*xSign/max(r.width, 0.001))
        let yScale = max(0.05, (point.y-opposite.y)*ySign/max(r.height, 0.001))
        return transform(item, point: { CGPoint(x: opposite.x+($0.x-opposite.x)*xScale, y: opposite.y+($0.y-opposite.y)*yScale) }, scale: max(0.05, (xScale+yScale)/2))
    }
    private static func transform(_ item: AnnotationItem, point f: (CGPoint) -> CGPoint, scale: CGFloat) -> AnnotationItem {
        var result = item
        func rect(_ r: CGRect) -> CGRect { let a = f(r.origin), b = f(CGPoint(x:r.maxX,y:r.maxY)); return CGRect(x:a.x,y:a.y,width:b.x-a.x,height:b.y-a.y).standardized }
        switch item.kind {
        case let .arrow(a,b): result.kind = .arrow(start:f(a),end:f(b))
        case let .line(a,b): result.kind = .line(start:f(a),end:f(b))
        case let .ruler(a,b): result.kind = .ruler(start:f(a),end:f(b))
        case let .rectangle(r,c): result.kind = .rectangle(rect:rect(r),cornerRadius:c)
        case let .ellipse(r): result.kind = .ellipse(rect:rect(r))
        case let .spotlight(r): result.kind = .spotlight(rect:rect(r))
        case let .pixelate(r,s): result.kind = .pixelate(rect:rect(r),scale:s)
        case let .blur(r,s): result.kind = .blur(rect:rect(r),radius:s)
        case let .erase(r,c): result.kind = .erase(rect:rect(r),fillColor:c)
        case let .pen(p): result.kind = .pen(points:p.map(f))
        case let .highlighter(p): result.kind = .highlighter(points:p.map(f))
        case let .eraserStroke(p,c): result.kind = .eraserStroke(points:p.map(f),fillColor:c)
        case let .mosaicBrush(p,s): result.kind = .mosaicBrush(points:p.map(f),scale:s)
        case let .text(o,t,s,b): result.kind = .text(origin:f(o),text:t,fontSize:max(1,s*scale),hasBackground:b)
        case let .counter(c,n): result.kind = .counter(center:f(c),number:n); result.strokeWidth *= scale
        }
        return result
    }
}
