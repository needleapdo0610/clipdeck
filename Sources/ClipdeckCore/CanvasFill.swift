import CoreGraphics
import CoreImage
import Foundation

/// Background used where the canvas extends past the captured screenshot and no real screen content is available.
public enum CanvasFillStyle: String, CaseIterable, Codable, Sendable {
    case frosted, vivid, darkGlass, lightFrost, gradient, aurora, solid, transparent

    public var title: String {
        switch self {
        case .frosted: return "Frosted"
        case .vivid: return "Vivid Blur"
        case .darkGlass: return "Dark Glass"
        case .lightFrost: return "Light Frost"
        case .gradient: return "Gradient"
        case .aurora: return "Aurora"
        case .solid: return "Solid"
        case .transparent: return "Transparent"
        }
    }
}

/// Full display capture kept with a region screenshot so the canvas can grow into the surrounding screen.
public struct CanvasSurroundings: @unchecked Sendable {
    public var image: CGImage
    /// Bottom-left origin of the base image inside `image`, in display pixels.
    public var baseOrigin: CGPoint
    public init(image: CGImage, baseOrigin: CGPoint) { self.image = image; self.baseOrigin = baseOrigin }

    /// Area of the display, expressed in base-image coordinates.
    public var boundsInBase: CGRect {
        CGRect(x: -baseOrigin.x, y: -baseOrigin.y, width: CGFloat(image.width), height: CGFloat(image.height))
    }

    /// Converts a top-left crop rect (as returned by region capture) into a bottom-left origin.
    public static func baseOrigin(cropTopLeft crop: CGRect, displayHeight: CGFloat) -> CGPoint {
        CGPoint(x: crop.minX, y: displayHeight - crop.maxY)
    }
}

public enum CanvasExpansion {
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
