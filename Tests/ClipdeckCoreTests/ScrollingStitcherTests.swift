import Foundation

import CoreGraphics
import Testing
@testable import ClipdeckCore

private func frame(_ rows: [UInt8]) -> CGImage {
    let width = 8, height = rows.count
    var bytes = [UInt8]()
    for value in rows { for _ in 0..<width { bytes += [value, value, value, 255] } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

@Test func stitchOverlapAndDuplicates() throws {
    let a = frame([10, 30, 50, 70, 90, 110])
    let b = frame([70, 90, 110, 130, 150, 170])
    let result = ScrollingStitcher.stitch(frames: [a, b, b], config: .init(minimumOverlap: 2, maximumMeanDifference: 0))
    #expect(result.totalHeight == 9 && result.framesMerged == 2 && result.duplicatesSkipped == 1)
    #expect(result.overlapOffsets == [3])
    let image = try #require(result.image)
    for (index, value) in [10, 30, 50, 70, 90, 110, 130, 150, 170].enumerated() {
        let sample = try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 2, y: 8-index)))
        #expect(abs(sample.r * 255 - Double(value)) < 2)
    }
}

@Test func stitchFallbackAndEmpty() {
    let result = ScrollingStitcher.stitch(frames: [frame([10, 20, 30]), frame([100, 110, 120])], config: .init(minimumOverlap: 2, maximumMeanDifference: 0))
    #expect(result.totalHeight == 6 && result.overlapOffsets == [0])
    #expect(ScrollingStitcher.stitch(frames: []).image == nil)
    #expect(ScrollingStitcher.stitch(frames: [frame([1, 2])]).totalHeight == 2)
}

@Test func stitchStaticBands() {
    let result = ScrollingStitcher.stitch(frames: [frame([200, 10, 20, 30, 40, 220]), frame([200, 30, 40, 50, 60, 220])], config: .init(headerHeight: 1, footerHeight: 1, minimumOverlap: 2, maximumMeanDifference: 0))
    #expect(result.totalHeight == 8 && result.overlapOffsets == [2])
}
