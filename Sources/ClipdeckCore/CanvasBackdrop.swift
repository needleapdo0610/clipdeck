import AppKit
import CoreGraphics
import CoreImage
import Foundation

enum CanvasBackdrop {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
    private static let cache = NSCache<NSString, CGImage>()

    static func draw(_ style: CanvasFillStyle, base: CGImage, canvas: CGRect, solid: AnnotationColor, pixelScale: CGFloat, in ctx: CGContext) {
        if style == .transparent { return }
        if style == .solid { ctx.setFillColor(solid.cgColor); ctx.fill(canvas); return }
        let width = max(1, min(4096, Int((canvas.width * pixelScale).rounded())))
        let height = max(1, min(4096, Int((canvas.height * pixelScale).rounded())))
        // Key on aspect and pixel size so the pattern is identical on screen and in export.
        let aspect = Int((CGFloat(width) / CGFloat(height) * 20).rounded())
        let key = "\(style.rawValue)|\(aspect)|\(style == .auto ? ObjectIdentifier(base).hashValue : 0)" as NSString
        if let image = cache.object(forKey: key) {
            ctx.saveGState(); ctx.interpolationQuality = .high; ctx.draw(image, in: canvas); ctx.restoreGState()
            return
        }
        let image: CGImage?
        switch style {
        case .rustStone, .concrete, .slate, .paper:
            image = texture(style, width: width, height: height)
        default:
            image = mesh(colors: style == .auto ? palette(of: base) : gradientColors(style), width: width, height: height)
        }
        guard let image else { return }
        cache.setObject(image, forKey: key)
        ctx.saveGState(); ctx.interpolationQuality = .high; ctx.draw(image, in: canvas); ctx.restoreGState()
    }

    // MARK: Mesh gradients

    private static func gradientColors(_ style: CanvasFillStyle) -> [NSColor] {
        switch style {
        case .lavender: return [color(0xB8A9DC), color(0xE8B9C2), color(0xF3D2B8), color(0xC9B6E4)]
        case .ocean: return [color(0x3F6FA8), color(0x4FA3AE), color(0x8FC9C4), color(0x5B86C4)]
        case .graphite: return [color(0x2C3038), color(0x454B57), color(0x5C6370), color(0x343943)]
        case .sand: return [color(0xE9D8BF), color(0xF4EADA), color(0xD9C1A2), color(0xEEDFC9)]
        case .mint: return [color(0xA9D8C4), color(0xDCE8CF), color(0x8FC4BE), color(0xBFE0CF)]
        case .sunset: return [color(0xE39AA0), color(0xF2BFA8), color(0xB98BB5), color(0xF0A98F)]
        case .midnight: return [color(0x1E2145), color(0x343A6E), color(0x4E4A7E), color(0x262A55)]
        default: return [color(0x7484AA), color(0xA3A9C4), color(0xB7A5B5), color(0x8C95B8)]
        }
    }

    /// Smooth multi-blob gradient rendered in 16-bit with sub-visible dithering, so there is no banding and no grain.
    private static func mesh(colors: [NSColor], width: Int, height: Int) -> CGImage? {
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let cg = colors.map { $0.usingColorSpace(.sRGB)!.cgColor }
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [cg[0], cg[2]] as CFArray, locations: nil) {
            bitmap.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: rect.maxX, y: 0), options: [])
        }
        let spots: [(CGFloat, CGFloat, CGFloat, Int)] = [(0.08, 0.92, 0.85, 1), (0.95, 0.12, 0.9, 2), (0.85, 0.95, 0.6, 3), (0.1, 0.08, 0.65, 1), (0.5, 0.5, 0.45, 2)]
        let longest = max(rect.width, rect.height)
        for spot in spots {
            let tint = cg[spot.3 % cg.count]
            let clear = tint.copy(alpha: 0)!
            guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [tint, tint.copy(alpha: 0.55)!, clear] as CFArray, locations: [0, 0.45, 1]) else { continue }
            let c = CGPoint(x: rect.width * spot.0, y: rect.height * spot.1)
            bitmap.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: longest * spot.2, options: [])
        }
        // Gentle light falloff from the top keeps the surface from looking flat.
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: 1, alpha: 0.10), CGColor(gray: 1, alpha: 0), CGColor(gray: 0, alpha: 0.10)] as CFArray, locations: [0, 0.5, 1]) {
            bitmap.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: 0), options: [])
        }
        // dither disabled
        return bitmap.makeImage()
    }

    /// Adds +-1/255 ordered noise, invisible to the eye but enough to break 8-bit banding.
    private static func dither(_ ctx: CGContext) {
        guard let data = ctx.data else { return }
        let w = ctx.width, h = ctx.height, stride = ctx.bytesPerRow / 2
        let p = data.assumingMemoryBound(to: UInt16.self)
        var seed: UInt32 = 0x2545F491
        for y in 0..<h {
            for x in 0..<w {
                seed = seed &* 1664525 &+ 1013904223
                let n = Int(seed >> 24) - 128
                let i = y * stride + x * 4
                for c in 0..<3 {
                    p[i + c] = UInt16(min(65535, max(0, Int(p[i + c]) + n)))
                }
            }
        }
    }

    // MARK: Procedural textures

    private struct TexturePalette { var dark: (CGFloat, CGFloat, CGFloat); var mid: (CGFloat, CGFloat, CGFloat); var light: (CGFloat, CGFloat, CGFloat); var accent: (CGFloat, CGFloat, CGFloat); var lightStrength: CGFloat; var shadowStrength: CGFloat }

    private static func rgb(_ hex: Int) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
    }

    private static func texture(_ style: CanvasFillStyle, width: Int, height: Int) -> CGImage? {
        let palette: TexturePalette
        switch style {
        case .rustStone: palette = TexturePalette(dark: rgb(0x2B1E17), mid: rgb(0x5E4230), light: rgb(0x96704C), accent: rgb(0xA4552A), lightStrength: 0.26, shadowStrength: 0.56)
        case .concrete: palette = TexturePalette(dark: rgb(0x6E6D6A), mid: rgb(0x9C9A95), light: rgb(0xC4C1BA), accent: rgb(0x8A8780), lightStrength: 0.16, shadowStrength: 0.26)
        case .slate: palette = TexturePalette(dark: rgb(0x1B222A), mid: rgb(0x333E49), light: rgb(0x55636F), accent: rgb(0x3E4C5A), lightStrength: 0.16, shadowStrength: 0.40)
        default: palette = TexturePalette(dark: rgb(0xCDBFA8), mid: rgb(0xE6DCCA), light: rgb(0xF6F0E4), accent: rgb(0xD8C8AE), lightStrength: 0.08, shadowStrength: 0.16)
        }
        // Render at a moderate size; texture detail does not need full resolution and upscaling stays smooth.
        // Always generate at a fixed resolution for this aspect so thumbnails cannot poison the cache.
        let ratio = CGFloat(width) / CGFloat(height)
        let w = max(2, Int(ratio >= 1 ? 1400 : 1400 * ratio)), h = max(2, Int(ratio >= 1 ? 1400 / ratio : 1400))
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        
        func noise(cells: Int, seed: UInt32) -> CIImage {
            // Seeded value noise, upsampled smoothly, so screen and export match exactly.
            let n = max(2, cells)
            var grid = [CGFloat](repeating: 0, count: n * n)
            var s = seed
            for i in 0..<(n * n) { s = s &* 1664525 &+ 1013904223; grid[i] = CGFloat(s >> 8) / CGFloat(1 << 24) }
            func smooth(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                let gy = CGFloat(y) / CGFloat(h) * CGFloat(n - 1)
                let y0 = min(n - 2, Int(gy)), fy = smooth(gy - CGFloat(y0))
                for x in 0..<w {
                    let gx = CGFloat(x) / CGFloat(w) * CGFloat(n - 1)
                    let x0 = min(n - 2, Int(gx)), fx = smooth(gx - CGFloat(x0))
                    let a = grid[y0 * n + x0], b = grid[y0 * n + x0 + 1], c = grid[(y0 + 1) * n + x0], d = grid[(y0 + 1) * n + x0 + 1]
                    let v = (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy
                    let byte = UInt8(min(255, max(0, v * 255)))
                    let i = (y * w + x) * 4
                    bytes[i] = byte; bytes[i+1] = byte; bytes[i+2] = byte
                }
            }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
            return CIImage(cgImage: image)
        }
        func grain(seed: UInt32) -> CIImage {
            var s = seed
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                s = s &* 1664525 &+ 1013904223
                let byte = UInt8(s >> 24)
                bytes[i*4] = byte; bytes[i*4+1] = byte; bytes[i*4+2] = byte
            }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            return CIImage(cgImage: image).clampedToExtent().applyingGaussianBlur(sigma: 0.7).cropped(to: extent)
        }
        // Large blotches, medium mottling, fine grain.
        let big = noise(cells: style == .rustStone ? 7 : 5, seed: 11)
        let medium = noise(cells: style == .rustStone ? 26 : 22, seed: 23)
        let fine = style == .rustStone ? noise(cells: 48, seed: 37) : grain(seed: 37)
        func contrast(_ image: CIImage, _ amount: CGFloat) -> CIImage {
            image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: amount, kCIInputBrightnessKey: 0])
        }
        var surface = contrast(big, 2.2).applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: contrast(medium, style == .rustStone ? 2.0 : 1.6)])
        surface = surface.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: contrast(fine, style == .rustStone ? 0.45 : 1.2)])
        // Map grayscale surface onto the palette.
        func vec(_ c: (CGFloat, CGFloat, CGFloat), _ scale: CGFloat = 1) -> CIVector { CIVector(x: c.0 * scale, y: c.1 * scale, z: c.2 * scale, w: 0) }
        let d = palette.dark, l = palette.light
        surface = surface.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: l.0 - d.0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: l.1 - d.1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: l.2 - d.2, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: d.0, y: d.1, z: d.2, w: 0)])
        // Rust / accent patches from a separate blotch field, thresholded softly.
        if style == .rustStone || style == .paper {
            let patches = contrast(noise(cells: style == .rustStone ? 12 : 9, seed: 71), 2.6)
                .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            let a = palette.accent
            let tinted = patches.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: style == .rustStone ? 0.55 : 0.35, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: a.0, y: a.1, z: a.2, w: 0)])
            surface = tinted.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: surface])
        }
        _ = vec

        guard var cg = ciContext.createCGImage(surface, from: extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) else { return nil }
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(cg, in: extent)
        drawWindowLight(in: bitmap, rect: extent, light: palette.lightStrength, shadow: palette.shadowStrength)
        guard let composed = bitmap.makeImage() else { return nil }
        cg = composed
        return cg
    }

    /// Soft diagonal bands of sunlight and shadow, like light through blinds or leaves.
    private static func drawWindowLight(in ctx: CGContext, rect: CGRect, light: CGFloat, shadow: CGFloat) {
        let w = rect.width, h = rect.height
        let longest = max(w, h)
        ctx.saveGState()
        ctx.clip(to: rect)
        // Work along a diagonal axis.
        ctx.translateBy(x: w / 2, y: h / 2)
        ctx.rotate(by: -0.42)
        let span = longest * 1.6
        // (center, width, isLight, strength) along the diagonal, in fractions of span.
        let bands: [(CGFloat, CGFloat, Bool, CGFloat)] = [
            (-0.46, 0.10, false, 0.7), (-0.34, 0.07, true, 0.9), (-0.25, 0.05, false, 0.8),
            (-0.12, 0.12, true, 1.0), (0.02, 0.06, false, 0.9), (0.10, 0.04, true, 0.6),
            (0.20, 0.10, false, 1.0), (0.33, 0.08, true, 0.8), (0.45, 0.09, false, 0.6)
        ]
        for band in bands {
            let peak = band.2 ? light * band.3 : shadow * band.3
            let tone: CGFloat = band.2 ? 1 : 0
            let c = CGColor(gray: tone, alpha: peak)
            let edge = CGColor(gray: tone, alpha: 0)
            guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [edge, c, c, edge] as CFArray, locations: [0, 0.2, 0.8, 1]) else { continue }
            let cx = band.0 * span, half = band.1 * span
            ctx.saveGState()
            ctx.clip(to: CGRect(x: cx - half, y: -span, width: half * 2, height: span * 2))
            ctx.drawLinearGradient(g, start: CGPoint(x: cx - half, y: 0), end: CGPoint(x: cx + half, y: 0), options: [])
            ctx.restoreGState()
        }
        ctx.restoreGState()
        // Soft vignette for depth.
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: shadow * 0.45)] as CFArray, locations: [0, 1]) {
            ctx.saveGState(); ctx.clip(to: rect)
            let r = hypot(w, h) / 2
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: w * 0.5, y: h * 0.55), startRadius: r * 0.45, endCenter: CGPoint(x: w * 0.5, y: h * 0.5), endRadius: r * 1.05, options: [.drawsAfterEndLocation])
            ctx.restoreGState()
        }
    }

    private static func color(_ rgb: Int) -> NSColor { NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1) }

    /// Dominant hues of the screenshot, tuned into a pleasant muted mesh.
    private static func palette(of image: CGImage) -> [NSColor] {
        let side = 16
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return gradientColors(.lavender)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return gradientColors(.lavender) }
        var bins = [(weight: CGFloat, x: CGFloat, y: CGFloat)](repeating: (0, 0, 0), count: 12)
        var grayWeight: CGFloat = 0, total: CGFloat = 0
        for i in 0..<(side * side) {
            let c = NSColor(srgbRed: CGFloat(data[i*4]) / 255, green: CGFloat(data[i*4+1]) / 255, blue: CGFloat(data[i*4+2]) / 255, alpha: 1)
            var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
            c.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
            total += 1
            if sat < 0.15 || bri < 0.12 { grayWeight += 1; continue }
            let weight = sat * (0.4 + bri * 0.6)
            let bin = min(11, Int(hue * 12))
            bins[bin].weight += weight
            bins[bin].x += cos(hue * 2 * .pi) * weight
            bins[bin].y += sin(hue * 2 * .pi) * weight
        }
        let ranked = bins.indices.sorted { bins[$0].weight > bins[$1].weight }
        var hues: [CGFloat] = []
        for index in ranked where bins[index].weight > 0 {
            var hue = atan2(bins[index].y, bins[index].x) / (2 * .pi)
            if hue < 0 { hue += 1 }
            // Muddy olive/brown hues become warm terracotta.
            if hue > 40/360 && hue < 80/360 { hue = 0.05 }
            if hues.allSatisfy({ min(abs($0 - hue), 1 - abs($0 - hue)) > 0.08 }) { hues.append(hue) }
            if hues.count == 2 { break }
        }
        if hues.isEmpty || grayWeight / max(total, 1) > 0.92 { return [color(0x8E9BB8), color(0xB4B8CC), color(0xC9BFCB), color(0x9AA6C2)] }
        let h0 = hues[0], h1 = hues.count > 1 ? hues[1] : (h0 + 0.08).truncatingRemainder(dividingBy: 1)
        return [
            NSColor(hue: h0, saturation: 0.42, brightness: 0.74, alpha: 1),
            NSColor(hue: h1, saturation: 0.34, brightness: 0.82, alpha: 1),
            NSColor(hue: h0, saturation: 0.28, brightness: 0.86, alpha: 1),
            NSColor(hue: h1, saturation: 0.46, brightness: 0.68, alpha: 1)
        ]
    }
}
