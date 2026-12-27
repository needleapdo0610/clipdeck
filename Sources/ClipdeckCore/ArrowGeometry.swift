import CoreGraphics
import Foundation

/// Geometry of a filled arrow whose tip sits exactly on the end point.
public enum ArrowGeometry {
    public struct Shape: Equatable, Sendable {
        public var tip: CGPoint
        /// Outline points: tail top, shaft top at head join, left wing, tip, right wing, shaft bottom at head join, tail bottom.
        public var outline: [CGPoint]
        public var tailCenter: CGPoint
        public var tailRadius: CGFloat
        public var hasShaft: Bool
        /// Distance from the tip to the head base, along the arrow axis.
        public var headLength: CGFloat
        /// Distance from the tip to where the shaft centerline ends.
        public var shaftEndDistance: CGFloat
        public var shaftHalfWidth: CGFloat
    }

    public static func headLength(strokeWidth: CGFloat, length: CGFloat) -> CGFloat {
        let w = max(1, strokeWidth)
        let ideal = max(w * 3.2, 10) + min(w, 8)
        return min(ideal, length)
    }

    public static func shape(from start: CGPoint, to end: CGPoint, strokeWidth: CGFloat) -> Shape? {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return nil }
        let w = max(1, strokeWidth)
        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        let head = headLength(strokeWidth: w, length: length)
        let headHalf = max(head * 0.44, w * 0.9)
        let shaftHalf = w / 2
        let tailHalf = shaftHalf * 0.7
        // The shaft ends exactly at the head base, so its sides meet the head's back edge cleanly.
        let joinDistance = head
        let base = CGPoint(x: end.x - ux * head, y: end.y - uy * head)
        let join = base
        let hasShaft = length - joinDistance > tailHalf * 0.5
        func offset(_ p: CGPoint, _ d: CGFloat) -> CGPoint { CGPoint(x: p.x + nx * d, y: p.y + ny * d) }
        var outline: [CGPoint] = []
        outline.append(offset(hasShaft ? start : base, hasShaft ? tailHalf : shaftHalf))
        outline.append(offset(join, shaftHalf))
        outline.append(offset(base, headHalf))
        outline.append(end)
        outline.append(offset(base, -headHalf))
        outline.append(offset(join, -shaftHalf))
        outline.append(offset(hasShaft ? start : base, hasShaft ? -tailHalf : -shaftHalf))
        return Shape(tip: end, outline: outline, tailCenter: start, tailRadius: tailHalf, hasShaft: hasShaft, headLength: head, shaftEndDistance: joinDistance, shaftHalfWidth: shaftHalf)
    }

    public static func path(from start: CGPoint, to end: CGPoint, strokeWidth: CGFloat) -> CGPath? {
        guard let s = shape(from: start, to: end, strokeWidth: strokeWidth) else { return nil }
        let p = s.outline
        let corner = max(0.5, min(max(1, strokeWidth) * 0.3, s.headLength * 0.1))
        let path = CGMutablePath()
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        if s.hasShaft {
            path.move(to: p[0])
            path.addLine(to: p[1])
            path.addArc(tangent1End: p[2], tangent2End: p[3], radius: corner)
            // The tip is a sharp point exactly at the end point.
            path.addLine(to: p[3])
            path.addLine(to: p[4])
            path.addArc(tangent1End: p[4], tangent2End: p[5], radius: corner)
            path.addLine(to: p[5])
            path.addLine(to: p[6])
            let angle = atan2(end.y - start.y, end.x - start.x)
            // Semicircle bulging behind the tail.
            path.addArc(center: s.tailCenter, radius: s.tailRadius, startAngle: angle - .pi / 2, endAngle: angle + .pi / 2, clockwise: true)
            path.closeSubpath()
        } else {
            path.move(to: mid(p[6], p[0]))
            for i in 0..<p.count {
                path.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % p.count], radius: corner)
            }
            path.closeSubpath()
        }
        _ = mid
        return path
    }
}
