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
        let textured = style == .rustStone || style == .concrete || style == .slate || style == .paper
        let key = "\(style.rawValue)|\(aspect)|\(textured ? "\(width)x\(height)" : "")|\(style == .auto ? ObjectIdentifier(base).hashValue : 0)" as NSString
        if let image = cache.object(forKey: key) {
            ctx.saveGState(); ctx.interpolationQuality = .high; ctx.draw(image, in: canvas); ctx.restoreGState()
            return
        }
        let image: CGImage?
        switch style {
        case .rustStone:
            image = rustStone(width: width, height: height)
        case .concrete, .slate, .paper:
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
        case .lavender: return [color(0xA99BDD), color(0xC3B4E6), color(0x8F86C9), color(0xD2C6EE)]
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
        // Generate at the requested pixel size so grain stays crisp at 2x and with large padding.
        let w = max(2, width), h = max(2, height)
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


    /// Dark warm rust-brown stone generated per pixel at the requested output size, so 2x exports stay crisp.
    private static func rustStone(width w: Int, height h: Int) -> CGImage? {
        func hash(_ x: Int, _ y: Int, _ seed: UInt32) -> Float {
            var n = UInt32(truncatingIfNeeded: x) &* 374761393 &+ UInt32(truncatingIfNeeded: y) &* 668265263 &+ seed &* 2246822519
            n = (n ^ (n >> 13)) &* 1274126177
            n ^= n >> 16
            return Float(n & 0xFFFFFF) / Float(0xFFFFFF)
        }
        // Gradient noise: no axis-aligned lattice, unlike value noise.
        func noise(_ x: Float, _ y: Float, _ seed: UInt32) -> Float {
            let xi = floor(x), yi = floor(y)
            let fx = x - xi, fy = y - yi
            let ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10), uy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
            let x0 = Int(xi), y0 = Int(yi)
            func dot(_ ox: Int, _ oy: Int) -> Float {
                let ang = hash(x0 + ox, y0 + oy, seed) * 2 * .pi
                return cos(ang) * (fx - Float(ox)) + sin(ang) * (fy - Float(oy))
            }
            let a = dot(0, 0), b = dot(1, 0), c = dot(0, 1), d = dot(1, 1)
            let v = (a + (b - a) * ux) * (1 - uy) + (c + (d - c) * ux) * uy
            return min(1, max(0, v * 0.72 + 0.5))
        }
        func fbm(_ x: Float, _ y: Float, _ seed: UInt32, octaves: Int, gain: Float = 0.5) -> Float {
            var sum: Float = 0, amp: Float = 0.5, norm: Float = 0, f: Float = 1
            var px = x, py = y
            for o in 0..<octaves {
                sum += amp * noise(px * f, py * f, seed &+ UInt32(o) * 101)
                norm += amp; amp *= gain; f *= 2.03
                let rx = px * 0.8 - py * 0.6, ry = px * 0.6 + py * 0.8
                px = rx + 17.3; py = ry + 9.1
            }
            return sum / norm
        }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = ctx.data else { return nil }
        let p = data.assumingMemoryBound(to: UInt8.self)
        let unit = Float(max(w, h)) / 1400
        let dark: (Float, Float, Float) = (0.149, 0.125, 0.102)  // ~#26201A
        let light: (Float, Float, Float) = (0.322, 0.255, 0.192) // ~#524131
        let grey: (Float, Float, Float) = (0.30, 0.28, 0.25)
        let ochre: (Float, Float, Float) = (0.58, 0.38, 0.18)
        let rust: (Float, Float, Float) = (0.50, 0.28, 0.13)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            for x in 0..<w {
                let px = Float(x) / unit, py = Float(y) / unit
                let wx = px + 28 * (fbm(px / 90, py / 90, 5, octaves: 2) - 0.5)
                let wy = py + 28 * (fbm(px / 90 + 3.7, py / 90 + 1.9, 6, octaves: 2) - 0.5)
                let broad = fbm(wx / 150, wy / 150, 11, octaves: 4)
                let medium = fbm(wx / 34, wy / 34, 23, octaves: 4, gain: 0.55)
                let grain = fbm(px / 1.8, py / 1.8, 37, octaves: 2)
                let speck = hash(x, y, 53)
                var t = 0.32 * broad + 0.36 * medium + 0.22 * grain + 0.10 * speck
                t = min(1, max(0, (t - 0.48) * 1.75 + 0.46))
                var r = dark.0 + (light.0 - dark.0) * t
                var g = dark.1 + (light.1 - dark.1) * t
                var b = dark.2 + (light.2 - dark.2) * t
                let greyField = fbm(wx / 48, wy / 48, 41, octaves: 3)
                let gk = min(1, max(0, (greyField - 0.55) / 0.2)) * 0.22
                r += (grey.0 - r) * gk; g += (grey.1 - g) * gk; b += (grey.2 - b) * gk
                let patch = fbm(wx / 18, wy / 18, 71, octaves: 3, gain: 0.6)
                let cluster = fbm(px / 64, py / 64, 91, octaves: 2)
                var pk = min(1, max(0, (patch - 0.60) / 0.14)) * min(1, max(0, (cluster - 0.46) / 0.14))
                pk = pow(pk, 1.15) * 0.48
                r += (ochre.0 - r) * pk; g += (ochre.1 - g) * pk; b += (ochre.2 - b) * pk
                let chip = 0.65 * noise(px / 1.5 + 4.2, py / 1.5 - 1.7, 77) + 0.35 * noise(px / 0.9, py / 0.9, 78)
                if chip > 0.76 && cluster > 0.48 && patch > 0.50 {
                    let k = min(1, (chip - 0.76) / 0.10) * 0.32
                    r += (rust.0 - r) * k; g += (rust.1 - g) * k; b += (rust.2 - b) * k
                }
                let i = (y * w + x) * 4
                p[i] = UInt8(min(255, max(0, r * 255)))
                p[i + 1] = UInt8(min(255, max(0, g * 255)))
                p[i + 2] = UInt8(min(255, max(0, b * 255)))
                p[i + 3] = 255
            }
        }
        return ctx.makeImage()
    }

    /// Soft diagonal window light laid over the finished image, including the card.
    /// Three broad mullion bands. The backdrop differs by about 45% between lit and shadow;
    /// `card`, in top-left pixel coordinates, is lit more gently so code stays readable.
    static func applyRustWindowLight(in ctx: CGContext, card: CGRect? = nil, cardRadius: CGFloat = 0) {
        guard let data = ctx.data else { return }
        let w = ctx.width, h = ctx.height, stride = ctx.bytesPerRow
        guard w > 1, h > 1 else { return }
        let p = data.assumingMemoryBound(to: UInt8.self)
        let span = Float(w + h)
        let cardRect = card
        let radius = Float(max(0, cardRadius))
        func smooth(_ t: Float) -> Float {
            let x = min(1, max(0, t))
            return x * x * (3 - 2 * x)
        }
        // Signed band: +1 light, -1 shadow. Wide feathered edges, flat middle.
        func band(_ u: Float, _ center: Float, _ half: Float, _ feather: Float) -> Float {
            let d = abs(u - center)
            return 1 - smooth((d - (half - feather)) / max(feather, 0.001))
        }
        func insideCard(_ x: Int, _ row: Int) -> Bool {
            guard let cardRect else { return false }
            let px = Float(x) + 0.5, py = Float(row) + 0.5
            let minX = Float(cardRect.minX), maxX = Float(cardRect.maxX)
            let minY = Float(cardRect.minY), maxY = Float(cardRect.maxY)
            if px < minX || px > maxX || py < minY || py > maxY { return false }
            let cx = min(max(px, minX + radius), maxX - radius)
            let cy = min(max(py, minY + radius), maxY - radius)
            let dx = px - cx, dy = py - cy
            return dx * dx + dy * dy <= radius * radius || radius == 0
        }
        DispatchQueue.concurrentPerform(iterations: h) { row in
            for x in 0..<w {
                // Bitmap rows start at the top. Bands slope from upper left toward lower right, matching the reference.
                let u = (Float(x) - Float(row) + Float(h)) / span
                let lightA = band(u, 0.22, 0.16, 0.10)
                let shadow = band(u, 0.50, 0.13, 0.09)
                let lightB = band(u, 0.78, 0.16, 0.10)
                let signed = min(1, lightA + lightB) - shadow
                let amount: Float = insideCard(x, row) ? 0.118 : 0.180
                let lum = 1 + amount * signed
                let warm = max(0, signed)
                let i = row * stride + x * 4
                let r = Float(p[i]) * lum * (1 + 0.045 * warm)
                let g = Float(p[i + 1]) * lum * (1 + 0.014 * warm)
                let b = Float(p[i + 2]) * lum * (1 - 0.030 * warm)
                p[i] = UInt8(min(255, max(0, r)))
                p[i + 1] = UInt8(min(255, max(0, g)))
                p[i + 2] = UInt8(min(255, max(0, b)))
            }
        }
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
