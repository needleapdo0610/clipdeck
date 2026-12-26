import CoreGraphics
import Foundation

public enum AnnotationTool: String, CaseIterable, Codable, Sendable {
    case select, arrow, line, rectangle, ellipse, pen, highlighter, spotlight, pixelate, blur, erase, text, counter, crop, ruler, eyedropper, mosaicBrush, cutout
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
        case .select: return "V"; case .arrow: return "A"; case .line: return "L"; case .rectangle: return "R"
        case .ellipse: return "O"; case .pen: return "P"; case .highlighter: return "H"; case .spotlight: return "S"
        case .pixelate: return "M"; case .blur: return "B"; case .erase: return "X"; case .text: return "T"
        case .counter: return "N"; case .crop: return "C"; case .ruler: return "U"; case .eyedropper: return "I"
        case .mosaicBrush: return "G"; case .cutout: return "K"
        }
    }
    public var usageHint: String {
        switch self {
        case .select: return "Click an annotation to select it, then press Delete"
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
        case .crop: return "Drag to select an area, press Return to apply"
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
        var canvasSize: CGSize; var annotations: [AnnotationItem]; var cropRect: CGRect?; var rotationSteps: Int; var backdrop: BackdropConfig; var baseIndex: Int
    }
    private var state: State
    private var undoStack: [State] = []; private var redoStack: [State] = []
    public var canvasSize: CGSize { state.canvasSize }
    public var annotations: [AnnotationItem] { state.annotations }
    public var cropRect: CGRect? { state.cropRect }
    public var rotationSteps: Int { state.rotationSteps }
    public var backdrop: BackdropConfig { state.backdrop }
    public var baseIndex: Int { state.baseIndex }
    public var canUndo: Bool { !undoStack.isEmpty }; public var canRedo: Bool { !redoStack.isEmpty }
    public var nextCounterNumber: Int { (annotations.compactMap { item -> Int? in if case let .counter(_, number) = item.kind { return number }; return nil }.max() ?? 0) + 1 }
    public init(canvasSize: CGSize, annotations: [AnnotationItem] = [], cropRect: CGRect? = nil, rotationSteps: Int = 0, backdrop: BackdropConfig = .init()) {
        state = State(canvasSize: canvasSize, annotations: annotations, cropRect: cropRect, rotationSteps: (rotationSteps % 4 + 4) % 4, backdrop: backdrop, baseIndex: 0)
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
            case let .text(origin,text,size,_): return CGRect(x: origin.x, y: origin.y, width: CGFloat(text.count) * size, height: size * 1.5).insetBy(dx: -t, dy: -t).contains(point)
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
    public static func eraserWidth(forStroke stroke: CGFloat) -> CGFloat {
        if stroke <= 1.5 { return 14 }
        if stroke <= 5 { return 26 }
        return 44
    }
    public static func mosaicWidth(forStroke stroke: CGFloat) -> CGFloat {
        if stroke <= 1.5 { return 16 }
        if stroke <= 5 { return 28 }
        return 46
    }
    public static func textSize(forStroke stroke: CGFloat) -> CGFloat {
        if stroke <= 1.5 { return 18 }
        if stroke <= 5 { return 26 }
        return 38
    }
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
