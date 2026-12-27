import CoreGraphics
import CoreImage
import Foundation

enum CanvasBackdrop {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// Draws the fill for `canvas` (document coordinates) into `ctx`, whose CTM is already in document coordinates.
    static func draw(_ style: CanvasFillStyle, base: CGImage, canvas: CGRect, solid: AnnotationColor, pixelScale: CGFloat, in ctx: CGContext) {
        switch style {
        case .transparent:
            return
        case .solid:
            ctx.setFillColor(solid.cgColor); ctx.fill(canvas)
        case .gradient:
            drawGradient(colors: palette(of: base), canvas: canvas, in: ctx)
            addNoise(canvas: canvas, alpha: 0.035, in: ctx)
        case .aurora:
            drawAurora(colors: palette(of: base), canvas: canvas, in: ctx)
            addNoise(canvas: canvas, alpha: 0.035, in: ctx)
        case .frosted, .vivid, .darkGlass, .lightFrost:
            if let image = blurred(style, base: base, canvas: canvas, pixelScale: pixelScale) {
                ctx.saveGState(); ctx.clip(to: canvas)
                ctx.interpolationQuality = .high
                ctx.draw(image, in: canvas)
                ctx.restoreGState()
            }
            if style == .darkGlass { drawVignette(canvas: canvas, in: ctx) }
            addNoise(canvas: canvas, alpha: style == .darkGlass ? 0.05 : 0.03, in: ctx)
        }
    }

    private static func blurred(_ style: CanvasFillStyle, base: CGImage, canvas: CGRect, pixelScale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: base).clampedToExtent()
        // Work at reduced resolution for speed; the blur hides the downscale.
        let target = CGFloat(900)
        let longest = max(canvas.width, canvas.height) * max(1, pixelScale)
        let down = min(1, target / max(longest, 1))
        let small = input.transformed(by: CGAffineTransform(scaleX: down, y: down))
        let cover = max(canvas.width / CGFloat(base.width), canvas.height / CGFloat(base.height)) * 1.08
        let scaled = small.transformed(by: CGAffineTransform(scaleX: cover, y: cover))
        let extent = scaled.extent
        let dx = (canvas.midX * down) - extent.midX, dy = (canvas.midY * down) - extent.midY
        let centered = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        let radius = max(canvas.width, canvas.height) * down * (style == .vivid ? 0.07 : 0.09)
        var output = centered.clampedToExtent().applyingGaussianBlur(sigma: Double(max(2, radius)))
        switch style {
        case .vivid:
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.75, kCIInputContrastKey: 1.08, kCIInputBrightnessKey: 0.02])
        case .darkGlass:
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15, kCIInputBrightnessKey: -0.16, kCIInputContrastKey: 1.05])
        case .lightFrost:
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.75, kCIInputBrightnessKey: 0.08])
            output = output.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.72, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.72, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.72, w: 0),
                "inputBiasVector": CIVector(x: 0.28, y: 0.28, z: 0.28, w: 0)])
        default:
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.2, kCIInputBrightnessKey: -0.02])
        }
        let crop = CGRect(x: canvas.minX * down, y: canvas.minY * down, width: canvas.width * down, height: canvas.height * down).integral
        return ciContext.createCGImage(output, from: crop)
    }

    private static func drawVignette(canvas: CGRect, in ctx: CGContext) {
        let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.38)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        ctx.saveGState(); ctx.clip(to: canvas)
        let radius = hypot(canvas.width, canvas.height) / 2
        ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: canvas.midX, y: canvas.midY), startRadius: radius * 0.35, endCenter: CGPoint(x: canvas.midX, y: canvas.midY), endRadius: radius, options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func drawGradient(colors: [CGColor], canvas: CGRect, in ctx: CGContext) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) else { return }
        ctx.saveGState(); ctx.clip(to: canvas)
        ctx.drawLinearGradient(gradient, start: CGPoint(x: canvas.minX, y: canvas.maxY), end: CGPoint(x: canvas.maxX, y: canvas.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func drawAurora(colors input: [CGColor], canvas: CGRect, in ctx: CGContext) {
        let colors = input.map { color -> CGColor in
            guard let c = color.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil), let comps = c.components, comps.count >= 3 else { return color }
            let l = 0.2126 * comps[0] + 0.7152 * comps[1] + 0.0722 * comps[2]
            func sat(_ v: CGFloat) -> CGFloat { min(1, max(0, l + (v - l) * 1.9)) }
            return CGColor(red: sat(comps[0]), green: sat(comps[1]), blue: sat(comps[2]), alpha: 1)
        }
        ctx.saveGState(); ctx.clip(to: canvas)
        ctx.setFillColor(colors[0]); ctx.fill(canvas)
        let spots: [(CGFloat, CGFloat, CGFloat)] = [(0.05, 0.9, 0.85), (0.95, 0.85, 0.8), (0.15, 0.05, 0.8), (0.9, 0.1, 0.75), (0.55, 0.55, 0.5)]
        for (i, spot) in spots.enumerated() {
            let color = colors[i % colors.count]
            let clear = color.copy(alpha: 0) ?? color
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color, clear] as CFArray, locations: [0, 1]) else { continue }
            let center = CGPoint(x: canvas.minX + canvas.width * spot.0, y: canvas.minY + canvas.height * spot.1)
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: max(canvas.width, canvas.height) * spot.2, options: [])
        }
        ctx.restoreGState()
    }

    /// Three harmonious colors sampled from the screenshot, softened toward a rich mid tone.
    static func palette(of image: CGImage) -> [CGColor] {
        let side = 24
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return [CGColor(gray: 0.3, alpha: 1), CGColor(gray: 0.5, alpha: 1), CGColor(gray: 0.4, alpha: 1)]
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [CGColor(gray: 0.4, alpha: 1)] }
        var buckets: [Int: (CGFloat, CGFloat, CGFloat, CGFloat)] = [:]
        for i in 0..<(side * side) {
            let r = CGFloat(data[i*4]) / 255, g = CGFloat(data[i*4+1]) / 255, b = CGFloat(data[i*4+2]) / 255
            let key = (Int(r * 5) * 36) + (Int(g * 5) * 6) + Int(b * 5)
            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC == 0 ? 0 : (maxC - minC) / maxC
            let weight = 0.35 + saturation
            let old = buckets[key] ?? (0, 0, 0, 0)
            buckets[key] = (old.0 + r * weight, old.1 + g * weight, old.2 + b * weight, old.3 + weight)
        }
        let sorted = buckets.values.sorted { $0.3 > $1.3 }
        var picked: [(CGFloat, CGFloat, CGFloat)] = []
        for bucket in sorted {
            let c = (bucket.0 / bucket.3, bucket.1 / bucket.3, bucket.2 / bucket.3)
            if picked.allSatisfy({ hypot(hypot($0.0 - c.0, $0.1 - c.1), $0.2 - c.2) > 0.18 }) { picked.append(c) }
            if picked.count == 3 { break }
        }
        while picked.count < 3 {
            let base = picked.last ?? (0.35, 0.4, 0.5)
            picked.append((min(1, base.0 + 0.15), min(1, base.1 + 0.1), min(1, base.2 + 0.2)))
        }
        return picked.map { c in
            // Slightly desaturate and keep luminance in a pleasant range.
            let l = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
            func tune(_ v: CGFloat) -> CGFloat {
                var x = l + (v - l) * 0.8
                if l > 0.78 { x *= 0.78 / l } else if l < 0.22 { x = x * 0.6 + 0.12 }
                return min(1, max(0, x))
            }
            return CGColor(red: tune(c.0), green: tune(c.1), blue: tune(c.2), alpha: 1)
        }
    }

    /// Deterministic fine grain so gradients don't band; identical on screen and in export.
    private static func addNoise(canvas: CGRect, alpha: CGFloat, in ctx: CGContext) {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt32 = 0x9E3779B9
        for i in 0..<(side * side) {
            seed = seed &* 1664525 &+ 1013904223
            let v = CGFloat(seed >> 24) / 255
            let a = alpha
            let premultiplied = UInt8((v * a * 255).rounded())
            pixels[i*4] = premultiplied; pixels[i*4+1] = premultiplied; pixels[i*4+2] = premultiplied; pixels[i*4+3] = UInt8((a * 255).rounded())
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let noise = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        ctx.saveGState(); ctx.clip(to: canvas)
        ctx.interpolationQuality = .none
        ctx.draw(noise, in: canvas, byTiling: true)
        ctx.restoreGState()
    }
}
