import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

public struct CutoutResult {
    public let image: CGImage
    public let bounds: CGRect
    public let mask: CGImage
}

public enum SubjectCutout {
    /// Expands a selection by `padding`, clamped to the image bounds. A click becomes a small box first.
    public static func paddedRegion(_ rect: CGRect, padding: CGFloat, imageSize: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: imageSize)
        var area = rect.standardized
        if area.width < 2 && area.height < 2 {
            area = CGRect(x: area.midX - 12, y: area.midY - 12, width: 24, height: 24)
        }
        return area.insetBy(dx: -padding, dy: -padding).intersection(bounds).integral
    }

    /// Picks instances whose mask overlaps the selection. Coordinates use a bottom-left origin.
    public static func instances(in labels: [UInt8], width: Int, height: Int, selection: CGRect, click: Bool) -> IndexSet {
        guard width > 0, height > 0, labels.count >= width * height else { return [] }
        let area = selection.standardized
        if click {
            let x = min(width - 1, max(0, Int(area.midX)))
            let yBottom = min(height - 1, max(0, Int(area.midY)))
            let row = height - 1 - yBottom
            let label = labels[row * width + x]
            if label != 0 { return IndexSet(integer: Int(label)) }
            // Click landed on background: fall back to the instance nearest the click inside a small radius.
        }
        var counts: [UInt8: Int] = [:]
        let minX = max(0, Int(floor(area.minX))), maxX = min(width - 1, Int(ceil(area.maxX)))
        let minY = max(0, Int(floor(area.minY))), maxY = min(height - 1, Int(ceil(area.maxY)))
        if minX <= maxX && minY <= maxY {
            for y in minY...maxY {
                let row = height - 1 - y
                for x in minX...maxX {
                    let label = labels[row * width + x]
                    if label != 0 { counts[label, default: 0] += 1 }
                }
            }
        }
        guard let best = counts.max(by: { $0.value < $1.value })?.key else { return [] }
        return IndexSet(integer: Int(best))
    }

    public static func extract(from image: CGImage, selection: CGRect, click: Bool) -> CutoutResult? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
        guard let scaled = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler) else { return nil }
        let labels = labelBytes(scaled, width: image.width, height: image.height)
        var chosen = instances(in: labels.bytes, width: labels.width, height: labels.height, selection: selection, click: click)
        if chosen.isEmpty {
            // If the selection missed every subject, keep the largest foreground instance only when the selection covers most of the image.
            let coverage = selection.standardized.width * selection.standardized.height / max(1, CGFloat(image.width * image.height))
            if coverage > 0.85 { chosen = observation.allInstances } else { return nil }
        }
        guard let masked = try? observation.generateMaskedImage(ofInstances: chosen, from: handler, croppedToInstancesExtent: false) else { return nil }
        let ci = CIImage(cvPixelBuffer: masked)
        let context = CIContext(options: nil)
        guard let full = context.createCGImage(ci, from: ci.extent) else { return nil }
        guard let bounds = opaqueBounds(full) else { return nil }
        let crop = CGRect(x: bounds.minX, y: CGFloat(full.height) - bounds.maxY, width: bounds.width, height: bounds.height).integral
        guard let cropped = full.cropping(to: crop) else { return nil }
        let maskCI = CIImage(cvPixelBuffer: scaled)
        let maskImage = context.createCGImage(maskCI, from: maskCI.extent) ?? cropped
        return CutoutResult(image: cropped, bounds: bounds, mask: maskImage)
    }

    /// Reads an instance mask into one byte per pixel. Row 0 is the top of the image.
    static func labelBytes(_ buffer: CVPixelBuffer, width: Int, height: Int) -> (bytes: [UInt8], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), w > 0, h > 0 else { return ([], 0, 0) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var bytes = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            for x in 0..<w {
                let value: Float
                if format == kCVPixelFormatType_OneComponent32Float {
                    value = row.assumingMemoryBound(to: Float.self)[x]
                } else {
                    value = Float(row.assumingMemoryBound(to: UInt8.self)[x])
                }
                bytes[y * w + x] = UInt8(max(0, min(255, value.rounded())))
            }
        }
        return (bytes, w, h)
    }

    /// Bounding box of non-transparent pixels, bottom-left origin.
    public static func opaqueBounds(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for row in 0..<h {
            for x in 0..<w {
                if data[(row * w + x) * 4 + 3] > 8 {
                    let y = h - 1 - row
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
