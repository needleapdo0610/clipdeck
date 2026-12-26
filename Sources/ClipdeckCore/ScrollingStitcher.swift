import CoreGraphics
import Foundation

public enum ScrollingStitcher {
    public struct Config: Sendable {
        public var headerHeight: Int; public var footerHeight: Int; public var minimumOverlap: Int; public var maximumMeanDifference: Double
        public init(headerHeight: Int = 0, footerHeight: Int = 0, minimumOverlap: Int = 1, maximumMeanDifference: Double = 3) {
            self.headerHeight = max(0, headerHeight); self.footerHeight = max(0, footerHeight); self.minimumOverlap = max(1, minimumOverlap); self.maximumMeanDifference = max(0, maximumMeanDifference)
        }
    }
    public struct StitchResult {
        public let image: CGImage?; public let totalHeight: Int; public let framesMerged: Int; public let duplicatesSkipped: Int; public let overlapOffsets: [Int]
    }
    private struct Frame {
        let image: CGImage; let pixels: [UInt8]; let signatures: [Double]
        init?(_ image: CGImage) {
            let w = image.width, h = image.height
            var data = [UInt8](repeating: 0, count: w*h*4)
            guard let context = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            self.image = image; self.pixels = data
            self.signatures = (0..<h).map { y in
                var sum = 0
                for x in 0..<w { let i = (y*w+x)*4; sum += Int(data[i])+Int(data[i+1])+Int(data[i+2]) }
                return Double(sum)/Double(w*3)
            }
        }
    }
    public static func stitch(frames: [CGImage], config: Config = .init()) -> StitchResult {
        guard let firstImage = frames.first, let first = Frame(firstImage) else { return StitchResult(image: nil, totalHeight: 0, framesMerged: 0, duplicatesSkipped: 0, overlapOffsets: []) }
        let firstFooter = min(config.footerHeight, firstImage.height)
        var previous = first, segments: [(CGImage, CGRect)] = [(firstImage, CGRect(x: 0, y: 0, width: firstImage.width, height: firstImage.height - firstFooter))]
        var height = firstImage.height - firstFooter, merged = 1, duplicates = 0, offsets: [Int] = []
        for image in frames.dropFirst() {
            guard image.width == firstImage.width, let next = Frame(image) else { continue }
            if next.image.height == previous.image.height && next.pixels == previous.pixels { duplicates += 1; continue }
            let header = min(config.headerHeight, min(previous.image.height, next.image.height)), footer = min(config.footerHeight, min(previous.image.height-header, next.image.height-header))
            let oldEnd = previous.image.height-footer, nextEnd = next.image.height-footer
            let maxOverlap = min(oldEnd-header, nextEnd-header)
            var overlap = 0, best = Double.infinity
            if maxOverlap >= config.minimumOverlap {
                for count in stride(from: maxOverlap, through: config.minimumOverlap, by: -1) {
                    let oldStart = oldEnd-count
                    let samples = min(count, 16)
                    var signatureDifference = 0.0
                    for sample in 0..<samples {
                        let row = samples == 1 ? 0 : sample * (count - 1) / (samples - 1)
                        signatureDifference += abs(previous.signatures[oldStart+row]-next.signatures[header+row])
                    }
                    if signatureDifference/Double(samples) > config.maximumMeanDifference { continue }
                    var difference = 0.0
                    for row in 0..<count {
                        let oldIndex = (oldStart+row)*image.width*4, newIndex = (header+row)*image.width*4
                        for x in 0..<image.width*4 { difference += Double(abs(Int(previous.pixels[oldIndex+x])-Int(next.pixels[newIndex+x]))) }
                    }
                    let mad = difference/Double(count*image.width*4)
                    if mad <= config.maximumMeanDifference && mad < best { best = mad; overlap = count; if mad == 0 { break } }
                }
            }
            let start = overlap > 0 ? header+overlap : header
            let end = nextEnd
            if start < end { let rect = CGRect(x: 0, y: start, width: image.width, height: end-start); segments.append((image, rect)); height += end-start }
            offsets.append(overlap); merged += 1; previous = next
        }
        let finalFooter = min(config.footerHeight, previous.image.height)
        if finalFooter > 0 {
            segments.append((previous.image, CGRect(x: 0, y: previous.image.height - finalFooter, width: firstImage.width, height: finalFooter)))
            height += finalFooter
        }
        guard let ctx = CGContext(data: nil, width: firstImage.width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return StitchResult(image: nil, totalHeight: height, framesMerged: merged, duplicatesSkipped: duplicates, overlapOffsets: offsets) }
        var top = 0
        for (image, rect) in segments {
            if let crop = image.cropping(to: rect) { ctx.draw(crop, in: CGRect(x: 0, y: height-top-Int(rect.height), width: firstImage.width, height: Int(rect.height))) }
            top += Int(rect.height)
        }
        return StitchResult(image: ctx.makeImage(), totalHeight: height, framesMerged: merged, duplicatesSkipped: duplicates, overlapOffsets: offsets)
    }
}
