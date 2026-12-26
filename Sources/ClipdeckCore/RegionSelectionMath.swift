import Foundation
import CoreGraphics

public enum RegionZoomLevel: Int, CaseIterable, Equatable, Sendable {
    case x1 = 1, x2 = 2, x4 = 4
    public var scale: CGFloat { CGFloat(rawValue) }
    public var label: String { "\(rawValue)×" }
    public func next() -> Self { switch self { case .x1: return .x2; case .x2: return .x4; case .x4: return .x1 } }
}
public enum NudgeDirection: Equatable, Sendable { case up, down, left, right }
public enum RegionSelectionMath {
    public static func visibleSourceRect(viewportSize size: CGSize, zoomCenter center: CGPoint, zoom: RegionZoomLevel) -> CGRect {
        let width = size.width / zoom.scale, height = size.height / zoom.scale
        return CGRect(x: min(max(0, center.x - width / 2), size.width - width), y: min(max(0, center.y - height / 2), size.height - height), width: width, height: height)
    }
    public static func viewToScreen(point: CGPoint, viewportSize: CGSize, zoomCenter: CGPoint, zoom: RegionZoomLevel) -> CGPoint {
        let rect = visibleSourceRect(viewportSize: viewportSize, zoomCenter: zoomCenter, zoom: zoom)
        return CGPoint(x: rect.minX + point.x / zoom.scale, y: rect.minY + point.y / zoom.scale)
    }
    public static func screenToView(point: CGPoint, viewportSize: CGSize, zoomCenter: CGPoint, zoom: RegionZoomLevel) -> CGPoint {
        let rect = visibleSourceRect(viewportSize: viewportSize, zoomCenter: zoomCenter, zoom: zoom)
        return CGPoint(x: (point.x - rect.minX) * zoom.scale, y: (point.y - rect.minY) * zoom.scale)
    }
    public static func cropPixelRect(selectionInPoints rect: CGRect, screenSizeInPoints size: CGSize, imagePixelSize pixels: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, pixels.width > 0, pixels.height > 0 else { return .zero }
        let clipped = rect.standardized.intersection(CGRect(origin: .zero, size: size))
        guard !clipped.isNull, !clipped.isEmpty else { return .zero }
        let sx = pixels.width / size.width, sy = pixels.height / size.height
        let x1 = max(0, (clipped.minX * sx).rounded()), x2 = min(pixels.width, (clipped.maxX * sx).rounded())
        let y1 = max(0, ((size.height - clipped.maxY) * sy).rounded()), y2 = min(pixels.height, ((size.height - clipped.minY) * sy).rounded())
        return CGRect(x: x1, y: y1, width: max(0, x2-x1), height: max(0, y2-y1))
    }
}
public struct RegionSelectionState: Equatable, Sendable {
    public var cursorPoint: CGPoint
    public var anchorPoint: CGPoint?
    public var activePoint: CGPoint?
    public var isDragging = false
    public var zoom: RegionZoomLevel = .x1
    public var zoomCenter: CGPoint
    public init(cursorPoint: CGPoint = .zero, anchorPoint: CGPoint? = nil, activePoint: CGPoint? = nil, isDragging: Bool = false, zoom: RegionZoomLevel = .x1, zoomCenter: CGPoint = .zero) {
        self.cursorPoint = cursorPoint; self.anchorPoint = anchorPoint; self.activePoint = activePoint; self.isDragging = isDragging; self.zoom = zoom; self.zoomCenter = zoomCenter
    }
    private func clamp(_ p: CGPoint, _ b: CGRect) -> CGPoint { CGPoint(x: min(max(p.x, b.minX), b.maxX), y: min(max(p.y, b.minY), b.maxY)) }
    public mutating func moveCursor(toScreenPoint p: CGPoint, bounds: CGRect) { cursorPoint = clamp(p, bounds); if isDragging || anchorPoint != nil { activePoint = cursorPoint } }
    public mutating func beginSelection(atScreenPoint p: CGPoint, bounds: CGRect) { cursorPoint = clamp(p, bounds); anchorPoint = cursorPoint; activePoint = cursorPoint; isDragging = true }
    public mutating func updateSelection(toScreenPoint p: CGPoint, bounds: CGRect) { cursorPoint = clamp(p, bounds); activePoint = cursorPoint }
    public mutating func finishDrag() { isDragging = false }
    public mutating func toggleZoom(bounds: CGRect) { zoom = zoom.next(); zoomCenter = clamp(activePoint ?? cursorPoint, bounds) }
    public mutating func nudge(direction: NudgeDirection, largeStep: Bool, scaleFactor: CGFloat, bounds: CGRect) {
        let step: CGFloat = (largeStep ? 10 : 1) / max(1, scaleFactor)
        var point = anchorPoint == nil ? cursorPoint : (activePoint ?? cursorPoint)
        switch direction { case .up: point.y += step; case .down: point.y -= step; case .left: point.x -= step; case .right: point.x += step }
        cursorPoint = clamp(point, bounds); if anchorPoint != nil { activePoint = cursorPoint }; if zoom != .x1 { zoomCenter = cursorPoint }
    }
    public var selectionRect: CGRect? { guard let a = anchorPoint, let b = activePoint else { return nil }; return CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y)) }
    public func pixelDimensions(scaleFactor: CGFloat) -> (width: Int, height: Int) { guard let rect = selectionRect else { return (0, 0) }; return (Int((rect.width * scaleFactor).rounded()), Int((rect.height * scaleFactor).rounded())) }
}

public enum RegionDragRelease: Equatable, Sendable { case confirm, cancel }

extension RegionSelectionMath {
    /// A drag confirms the selection; a plain click (movement within `clickThreshold` points) cancels capture, like Esc.
    public static func dragRelease(from start: CGPoint, to end: CGPoint, clickThreshold: CGFloat = 4) -> RegionDragRelease {
        hypot(end.x - start.x, end.y - start.y) > clickThreshold ? .confirm : .cancel
    }
}
