import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum AnnotationRenderer {
    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    /// `pixelScale` renders at a multiple of image pixels, so on-screen previews stay sharp when zoomed.
    public static func render(baseImage: CGImage, document: AnnotationDocument, pixelScale: CGFloat = 1, solidFill: AnnotationColor = AnnotationColor(r: 0.18, g: 0.2, b: 0.25)) -> CGImage? {
        let w = baseImage.width, h = baseImage.height
        let baseBounds = CGRect(x: 0, y: 0, width: w, height: h)
        let canvas = document.canvasRect.integral
        guard canvas.width >= 1, canvas.height >= 1 else { return nil }
        let scale = max(0.05, pixelScale)
        let outW = max(1, Int((canvas.width * scale).rounded())), outH = max(1, Int((canvas.height * scale).rounded()))
        guard let ctx = context(outW, outH) else { return nil }
        let sx = CGFloat(outW) / canvas.width, sy = CGFloat(outH) / canvas.height
        ctx.scaleBy(x: sx, y: sy)
        ctx.translateBy(x: -canvas.minX, y: -canvas.minY)
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        let expanded = CanvasExpansion.extendsOutside(canvas, covered: baseBounds)
        if expanded { CanvasBackdrop.draw(document.canvasFill, base: baseImage, canvas: canvas, solid: solidFill, pixelScale: scale, in: ctx) }
        let content = canvas.intersection(baseBounds)
        if !content.isNull && !content.isEmpty {
            let framed = document.windowFrame
            let barHeight = framed ? min(64, max(26, content.width * 0.032)) : 0
            let outer = CGRect(x: content.minX, y: content.minY, width: content.width, height: content.height + barHeight)
            let radius = min(22, max(8, min(content.width, content.height) * 0.012))
            let path = CGPath(roundedRect: outer, cornerWidth: radius, cornerHeight: radius, transform: nil)
            if expanded || framed {
                if document.canvasFill != .transparent { for (blur, alpha, offset) in [(min(content.width, content.height) * 0.07, 0.34, min(content.width, content.height) * 0.025), (min(content.width, content.height) * 0.012, 0.30, min(content.width, content.height) * 0.004)] {
                    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur, color: CGColor(gray: 0, alpha: alpha))
                    ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath(); ctx.restoreGState()
                } }
                ctx.saveGState(); ctx.addPath(path); ctx.clip()
            } else { ctx.saveGState() }
            ctx.draw(baseImage, in: baseBounds)
            if framed {
                let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                sample?.draw(baseImage, in: CGRect(x: 0, y: -9, width: 1, height: 10))
                let p = sample?.data?.assumingMemoryBound(to: UInt8.self)
                let dark = p.map { Int($0[0]) + Int($0[1]) + Int($0[2]) < 384 } ?? true
                ctx.setFillColor(CGColor(gray: dark ? 0.17 : 0.925, alpha: 1))
                ctx.fill(CGRect(x: content.minX, y: content.maxY, width: content.width, height: barHeight))
                ctx.setFillColor(CGColor(gray: dark ? 0.08 : 0.75, alpha: 1)); ctx.fill(CGRect(x: content.minX, y: content.maxY, width: content.width, height: 1))
                let dot = min(12, max(7, barHeight * 0.32))
                let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 95/255, 87/255), (254/255, 188/255, 46/255), (40/255, 200/255, 64/255)]
                for (i, c) in colors.enumerated() {
                    ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
                    ctx.fillEllipse(in: CGRect(x: content.minX + barHeight * 0.35 + CGFloat(i) * dot * 1.7, y: content.maxY + (barHeight-dot)/2, width: dot, height: dot))
                }
            }
            ctx.restoreGState()
        }
        func bitmapRect(_ rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX - canvas.minX) * sx, y: (rect.minY - canvas.minY) * sy, width: rect.width * sx, height: rect.height * sy)
        }
        let ciContext = CIContext(options: nil)
        var spotlightRendered = false
        for item in document.annotations {
            ctx.setStrokeColor(item.color.cgColor); ctx.setFillColor(item.color.cgColor)
            ctx.setLineWidth(max(0.1, item.strokeWidth)); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            switch item.kind {
            case let .pixelate(rect, scale), let .blur(rect, scale):
                guard let current = ctx.makeImage() else { continue }
                let input = CIImage(cgImage: current)
                let filter: CIFilter?
                if case .pixelate = item.kind { filter = CIFilter(name: "CIPixellate", parameters: [kCIInputImageKey: input, kCIInputScaleKey: max(1, scale * sx)]) }
                else { filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputImageKey: input.clampedToExtent(), kCIInputRadiusKey: max(0, scale * sx)]) }
                let area = rect.standardized.intersection(canvas).integral
                let pixels = bitmapRect(area).integral
                if !area.isNull, !area.isEmpty, let output = filter?.outputImage, let image = ciContext.createCGImage(output, from: pixels) { ctx.draw(image, in: area) }
            case let .erase(rect, color): ctx.setFillColor(color.cgColor); ctx.fill(rect.standardized)
            case let .eraserStroke(points, color):
                guard let first = points.first else { continue }
                ctx.saveGState(); ctx.setStrokeColor(color.cgColor); ctx.setFillColor(color.cgColor)
                ctx.setLineWidth(max(1, item.strokeWidth)); ctx.setLineCap(.round); ctx.setLineJoin(.round)
                if points.count == 1 {
                    let r = max(1, item.strokeWidth) / 2
                    ctx.fillEllipse(in: CGRect(x: first.x-r, y: first.y-r, width: r*2, height: r*2))
                } else {
                    strokeFreehand(points, in: ctx)
                }
                ctx.restoreGState()
            case let .mosaicBrush(points, scale):
                guard let first = points.first, let current = ctx.makeImage() else { continue }
                let input = CIImage(cgImage: current)
                let filter = CIFilter(name: "CIPixellate", parameters: [kCIInputImageKey: input, kCIInputScaleKey: max(1, scale)])
                let full = canvas
                guard let output = filter?.outputImage, let pixelated = ciContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: outW, height: outH)) else { continue }
                ctx.saveGState()
                if points.count == 1 {
                    let r = max(1, item.strokeWidth) / 2
                    ctx.fillEllipse(in: CGRect(x: first.x-r, y: first.y-r, width: r*2, height: r*2))
                    ctx.addEllipse(in: CGRect(x: first.x-r, y: first.y-r, width: r*2, height: r*2))
                    ctx.clip()
                } else {
                    let path = freehandPath(points)
                    ctx.addPath(path.copy(strokingWithWidth: max(1, item.strokeWidth), lineCap: .round, lineJoin: .round, miterLimit: 2))
                    ctx.clip()
                }
                ctx.interpolationQuality = .none
                ctx.draw(pixelated, in: full)
                ctx.restoreGState()
            case .spotlight:
                guard !spotlightRendered else { continue }
                spotlightRendered = true
                ctx.saveGState()
                ctx.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.clip()
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setBlendMode(.clear)
                for spotlight in document.annotations {
                    if case let .spotlight(rect) = spotlight.kind { ctx.fill(rect.standardized) }
                }
                ctx.endTransparencyLayer(); ctx.restoreGState()
            case let .line(start, end), let .ruler(start, end):
                ctx.move(to: start); ctx.addLine(to: end); ctx.strokePath()
                if case .ruler = item.kind { drawText(PixelRuler.measure(from: start, to: end).label, at: end, size: 12, color: item.color.cgColor, background: true, in: ctx) }
            case let .arrow(start, end):
                if let path = ArrowGeometry.path(from: start, to: end, strokeWidth: item.strokeWidth) { ctx.addPath(path); ctx.fillPath() }
            case let .rectangle(rect, radius):
                let box = rect.standardized.insetBy(dx: 0, dy: 0)
                let r = min(max(radius, item.strokeWidth * 1.5), min(box.width, box.height) / 2)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: max(0, r), cornerHeight: max(0, r), transform: nil)); ctx.strokePath()
            case let .ellipse(rect): ctx.strokeEllipse(in: rect.standardized)
            case let .pen(points), let .highlighter(points):
                guard let first = points.first else { continue }
                ctx.saveGState(); if case .highlighter = item.kind { ctx.setAlpha(0.35) }
                ctx.move(to: first)
                if points.count == 1 { ctx.addLine(to: first) }
                else if points.count == 2 { ctx.addLine(to: points[1]) }
                else { for i in 1..<points.count { let p = points[i], previous = points[i-1]; ctx.addQuadCurve(to: CGPoint(x: (p.x+previous.x)/2, y: (p.y+previous.y)/2), control: previous) }; ctx.addLine(to: points.last!) }
                ctx.strokePath(); ctx.restoreGState()
            case let .text(origin, text, size, background): drawText(text, at: origin, size: size, color: item.color.cgColor, background: background, outline: true, in: ctx)
            case let .counter(center, number):
                let radius = max(12, item.strokeWidth * 4); ctx.fillEllipse(in: CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
                drawText("\(number)", at: CGPoint(x: center.x-radius*0.4, y: center.y-radius*0.4), size: radius, color: AnnotationColor.white.cgColor, background: false, in: ctx)
            }
        }
        guard var image = ctx.makeImage() else { return nil }
        let steps = document.rotationSteps
        if steps != 0 {
            let width = steps % 2 == 0 ? image.width : image.height, height = steps % 2 == 0 ? image.height : image.width
            guard let rotated = context(width, height) else { return nil }
            rotated.translateBy(x: CGFloat(width)/2, y: CGFloat(height)/2); rotated.rotate(by: -CGFloat(steps) * .pi/2)
            rotated.draw(image, in: CGRect(x: -CGFloat(image.width)/2, y: -CGFloat(image.height)/2, width: CGFloat(image.width), height: CGFloat(image.height)))
            guard let result = rotated.makeImage() else { return nil }; image = result
        }
        if document.backdrop.enabled { return backdrop(image, config: document.backdrop) }
        return image
    }

    private static func freehandPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 { path.addLine(to: points[1]) }
        else {
            for i in 1..<points.count {
                let p = points[i], previous = points[i-1]
                path.addQuadCurve(to: CGPoint(x: (p.x+previous.x)/2, y: (p.y+previous.y)/2), control: previous)
            }
            path.addLine(to: points.last!)
        }
        return path
    }
    private static func strokeFreehand(_ points: [CGPoint], in ctx: CGContext) {
        ctx.addPath(freehandPath(points)); ctx.strokePath()
    }
    private static func drawText(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, background: Bool, outline: Bool = false, in ctx: CGContext) {
        let font = CTFontCreateWithName(".AppleSystemUIFont" as CFString, max(1, size), nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        if background { ctx.saveGState(); ctx.setFillColor(CGColor(gray: 0, alpha: 0.8)); ctx.addPath(CGPath(roundedRect: CGRect(x: point.x-5, y: point.y-4, width: max(bounds.width, 1)+10, height: max(bounds.height, size)+8), cornerWidth: 6, cornerHeight: 6, transform: nil)); ctx.fillPath(); ctx.restoreGState() }
        if outline && !background {
            let comps = color.components ?? [0, 0, 0, 1]
            let luminance = comps.count >= 3 ? 0.2126*comps[0] + 0.7152*comps[1] + 0.0722*comps[2] : comps[0]
            let halo = luminance > 0.55 ? CGColor(gray: 0, alpha: 0.85) : CGColor(gray: 1, alpha: 0.9)
            let haloLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): halo]))
            let d = max(1, size / 14)
            for (dx, dy) in [(-d, 0), (d, 0), (0, -d), (0, d), (-d, -d), (d, d), (-d, d), (d, -d)] {
                ctx.textPosition = CGPoint(x: point.x + dx, y: point.y + dy); CTLineDraw(haloLine, ctx)
            }
        }
        ctx.textPosition = point; CTLineDraw(line, ctx)
    }
    private static func backdrop(_ image: CGImage, config: BackdropConfig) -> CGImage? {
        let padding = max(0, config.padding), width = Int(ceil(CGFloat(image.width)+padding*2)), height = Int(ceil(CGFloat(image.height)+padding*2))
        guard let ctx = context(width, height) else { return nil }
        let colors: [CGColor]
        switch config.preset {
        case .nordFrost: colors = [CGColor(red: 0.53, green: 0.75, blue: 0.82, alpha: 1), CGColor(red: 0.37, green: 0.51, blue: 0.67, alpha: 1)]
        case .sunset: colors = [CGColor(red: 1, green: 0.65, blue: 0.42, alpha: 1), CGColor(red: 0.65, green: 0.25, blue: 0.48, alpha: 1)]
        case .ocean: colors = [CGColor(red: 0.2, green: 0.75, blue: 0.8, alpha: 1), CGColor(red: 0.08, green: 0.25, blue: 0.55, alpha: 1)]
        case .midnight: colors = [CGColor(red: 0.2, green: 0.22, blue: 0.4, alpha: 1), CGColor(red: 0.05, green: 0.06, blue: 0.14, alpha: 1)]
        case .slate: colors = [CGColor(gray: 0.5, alpha: 1), CGColor(gray: 0.25, alpha: 1)]
        case .cleanWhite: colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1)]
        }
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) { ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: []) }
        let rect = CGRect(x: padding, y: padding, width: CGFloat(image.width), height: CGFloat(image.height))
        let path = CGPath(roundedRect: rect, cornerWidth: max(0, config.cornerRadius), cornerHeight: max(0, config.cornerRadius), transform: nil)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: max(0, config.shadowRadius), color: CGColor(gray: 0, alpha: 0.45)); ctx.addPath(path); ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath(); ctx.restoreGState()
        ctx.addPath(path); ctx.clip(); ctx.draw(image, in: rect)
        return ctx.makeImage()
    }
    public static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData(); guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil); return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
    public static func sampleColor(in image: CGImage, at point: CGPoint) -> AnnotationColor? { sampleAverageColor(in: image, in: CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)) }
    public static func sampleAverageColor(in image: CGImage, in rect: CGRect) -> AnnotationColor? {
        let area = rect.standardized.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !area.isNull, !area.isEmpty, let crop = image.cropping(to: CGRect(x: area.minX, y: CGFloat(image.height)-area.maxY, width: area.width, height: area.height)), let ctx = context(1, 1) else { return nil }
        ctx.interpolationQuality = .high; ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let alpha = Double(data[3])/255; guard alpha > 0 else { return AnnotationColor(r: 0, g: 0, b: 0, a: 0) }
        return AnnotationColor(r: Double(data[0])/255/alpha, g: Double(data[1])/255/alpha, b: Double(data[2])/255/alpha, a: alpha)
    }
}

extension AnnotationRenderer {
    /// Estimates the local background around a point by averaging a ring of samples, so an eraser stroke blends into the screenshot.
    public static func localBackgroundColor(in image: CGImage, around point: CGPoint, radius: CGFloat = 22) -> AnnotationColor {
        var samples: [AnnotationColor] = []
        let rings: [CGFloat] = [radius, radius * 0.65]
        for ring in rings {
            for i in 0..<12 {
                let angle = CGFloat(i) / 12 * .pi * 2
                let p = CGPoint(x: point.x + cos(angle) * ring, y: point.y + sin(angle) * ring)
                guard p.x >= 0, p.y >= 0, p.x < CGFloat(image.width), p.y < CGFloat(image.height) else { continue }
                if let c = sampleColor(in: image, at: p), c.a > 0.05 { samples.append(c) }
            }
        }
        guard !samples.isEmpty else { return sampleColor(in: image, at: point) ?? .white }
        // Use the median-ish sample: sort by luminance and pick the middle to avoid mixing foreground ink.
        let sorted = samples.sorted { (0.2126*$0.r + 0.7152*$0.g + 0.0722*$0.b) < (0.2126*$1.r + 0.7152*$1.g + 0.0722*$1.b) }
        return sorted[sorted.count / 2]
    }
}
