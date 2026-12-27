import CoreGraphics

enum CanvasCard {
    static func shadow(path: CGPath, contentSize: CGSize, in ctx: CGContext) {
        let side = min(contentSize.width, contentSize.height)
        for (blur, alpha, offset) in [(side * 0.07, 0.34, side * 0.025), (side * 0.012, 0.30, side * 0.004)] {
            ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur, color: CGColor(gray: 0, alpha: alpha))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath(); ctx.restoreGState()
        }
    }
    static func titleBar(content: CGRect, barHeight: CGFloat, color: CGColor, separator: CGColor?, in ctx: CGContext) {
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: content.minX, y: content.maxY, width: content.width, height: barHeight))
        if let separator { ctx.setFillColor(separator); ctx.fill(CGRect(x: content.minX, y: content.maxY, width: content.width, height: 1)) }
        trafficLights(content: content, barHeight: barHeight, in: ctx)
    }
    static func trafficLights(content: CGRect, barHeight: CGFloat, in ctx: CGContext) {
        let dot = min(12, max(7, barHeight * 0.32))
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 95/255, 87/255), (254/255, 188/255, 46/255), (40/255, 200/255, 64/255)]
        for (i, c) in colors.enumerated() {
            ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: content.minX + barHeight * 0.35 + CGFloat(i) * dot * 1.7, y: content.maxY + (barHeight-dot)/2, width: dot, height: dot))
        }
    }
}
