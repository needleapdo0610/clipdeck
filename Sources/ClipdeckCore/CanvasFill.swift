import CoreGraphics
import CoreImage
import Foundation

public enum CanvasFillStyle: String, CaseIterable, Codable, Sendable {
    case auto, lavender, ocean, graphite, sand, mint, sunset, midnight, rustStone, concrete, slate, paper, solid, transparent
    public var title: String {
        switch self {
        case .rustStone: return "Rust Stone"
        default: return rawValue.capitalized
        }
    }
}

public enum CanvasExpansion {
    public static func padded(_ canvas: CGRect, base: CGRect, fraction: CGFloat, minimum: CGFloat) -> CGRect {
        let intersection = canvas.intersection(base)
        let content = intersection.isNull || intersection.isEmpty ? canvas : intersection
        let amount = max(minimum, min(content.width, content.height) * fraction).rounded(.up)
        return content.insetBy(dx: -amount, dy: -amount).integral
    }

    public static func removingPadding(_ canvas: CGRect, base: CGRect) -> CGRect {
        let intersection = canvas.intersection(base)
        return intersection.isNull || intersection.isEmpty ? canvas : intersection
    }

    /// True when `canvas` reaches outside `covered`.
    public static func extendsOutside(_ canvas: CGRect, covered: CGRect) -> Bool {
        let c = canvas.standardized, k = covered.standardized
        return c.minX < k.minX - 0.5 || c.minY < k.minY - 0.5 || c.maxX > k.maxX + 0.5 || c.maxY > k.maxY + 0.5
    }

    /// Resizes `rect` by moving one handle to `point`. Handles use normalized positions.
    public static func resize(_ rect: CGRect, handle: CropHandle, to point: CGPoint, minimum: CGFloat = 4) -> CGRect {
        var r = rect.standardized
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if handle.movesLeft { minX = min(point.x, maxX - minimum) }
        if handle.movesRight { maxX = max(point.x, minX + minimum) }
        if handle.movesBottom { minY = min(point.y, maxY - minimum) }
        if handle.movesTop { maxY = max(point.y, minY + minimum) }
        r = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return r
    }
}

public enum CropHandle: CaseIterable, Sendable {
    case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    public var movesLeft: Bool { self == .bottomLeft || self == .left || self == .topLeft }
    public var movesRight: Bool { self == .bottomRight || self == .right || self == .topRight }
    public var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    public var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    public func position(in rect: CGRect) -> CGPoint {
        let r = rect.standardized
        let x = movesLeft ? r.minX : (movesRight ? r.maxX : r.midX)
        let y = movesBottom ? r.minY : (movesTop ? r.maxY : r.midY)
        return CGPoint(x: x, y: y)
    }
}
