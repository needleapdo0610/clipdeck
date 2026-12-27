import CoreGraphics
import Foundation
import Testing
@testable import ClipdeckCore

private func solidImage(width: Int, height: Int, color: CGColor = CGColor(red: 0.4, green: 0.5, blue: 0.7, alpha: 1)) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(color)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func pixels(_ image: CGImage) -> [UInt8] {
    let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4))
}

@Suite struct EditorQualityTests {
    @Test func arrowTipIsTheEndPoint() throws {
        let end = CGPoint(x: 180, y: 140)
        let shape = try #require(ArrowGeometry.shape(from: CGPoint(x: 20, y: 30), to: end, strokeWidth: 13))
        #expect(shape.tip == end)
        #expect(shape.outline.contains(end))
        let path = try #require(ArrowGeometry.path(from: CGPoint(x: 20, y: 30), to: end, strokeWidth: 13))
        #expect(abs(path.boundingBox.maxX - end.x) < 0.01 || abs(path.boundingBox.maxY - end.y) < 0.01 || path.boundingBox.contains(end))
        // No part of the arrow extends past the tip along the arrow direction.
        let start = CGPoint(x: 20, y: 30)
        let length = hypot(end.x - start.x, end.y - start.y)
        let ux = (end.x - start.x) / length, uy = (end.y - start.y) / length
        var maxProjection = -CGFloat.infinity
        path.applyWithBlock { element in
            let points = element.pointee.points
            let count: Int
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            for i in 0..<count {
                let p = points[i]
                maxProjection = max(maxProjection, (p.x - start.x) * ux + (p.y - start.y) * uy)
            }
        }
        #expect(maxProjection <= length + 0.01)
    }

    @Test func arrowShaftEndsAtOrBeforeHeadBase() throws {
        for width: CGFloat in AnnotationBrush.strokePresets {
            let shape = try #require(ArrowGeometry.shape(from: .zero, to: CGPoint(x: 300, y: 0), strokeWidth: width))
            #expect(shape.shaftEndDistance >= shape.headLength - 0.001)
            #expect(shape.headLength > width)
        }
        // Rendered pixels just past the tip stay background.
        let base = solidImage(width: 240, height: 120, color: CGColor(gray: 1, alpha: 1))
        var doc = AnnotationDocument(canvasSize: CGSize(width: 240, height: 120))
        doc.addAnnotation(AnnotationItem(kind: .arrow(start: CGPoint(x: 20, y: 60), end: CGPoint(x: 200, y: 60)), color: .black, strokeWidth: 13))
        let out = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
        let px = pixels(out)
        func dark(_ x: Int, _ y: Int) -> Bool { px[(y * out.width + x) * 4] < 80 }
        // Image rows are top-left in pixel buffer; y=60 from bottom is row 59.
        #expect(dark(190, 59))
        #expect(!dark(204, 59))
        #expect(!dark(202, 59))
    }

    @Test func strokeAndMosaicPresets() {
        #expect(AnnotationBrush.strokePresets.count == 5)
        #expect(AnnotationBrush.strokePresets == AnnotationBrush.strokePresets.sorted())
        #expect(AnnotationBrush.mosaicPresets.count == 5)
        #expect(AnnotationBrush.mosaicPresets == AnnotationBrush.mosaicPresets.sorted())
        let text = AnnotationBrush.strokePresets.map { AnnotationBrush.textSize(forStroke: $0) }
        #expect(text == text.sorted())
        #expect(Set(text).count == 5)
        let eraser = AnnotationBrush.strokePresets.map { AnnotationBrush.eraserWidth(forStroke: $0) }
        #expect(Set(eraser).count == 5)
    }

    @Test func exportPixelSizeMatchesSource() throws {
        let base = solidImage(width: 321, height: 123)
        var doc = AnnotationDocument(canvasSize: CGSize(width: 321, height: 123))
        doc.addAnnotation(AnnotationItem(kind: .rectangle(rect: CGRect(x: 10, y: 10, width: 100, height: 50), cornerRadius: 8), color: .yellow, strokeWidth: 6))
        doc.addAnnotation(AnnotationItem(kind: .text(origin: CGPoint(x: 20, y: 80), text: "Hi", fontSize: 30, hasBackground: false), color: .white, strokeWidth: 4))
        let out = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
        #expect(out.width == 321 && out.height == 123)
        let hi = try #require(AnnotationRenderer.render(baseImage: base, document: doc, pixelScale: 2))
        #expect(hi.width == 642 && hi.height == 246)
    }

    @Test func outwardExpansionUsesSurroundingsAndPadding() throws {
        // Display 400x300, base crop at top-left (100, 50) size 120x80 -> bottom-left origin (100, 300-130).
        let display = solidImage(width: 400, height: 300, color: CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
        let origin = CanvasSurroundings.baseOrigin(cropTopLeft: CGRect(x: 100, y: 50, width: 120, height: 80), displayHeight: 300)
        #expect(origin == CGPoint(x: 100, y: 170))
        let surroundings = CanvasSurroundings(image: display, baseOrigin: origin)
        #expect(surroundings.boundsInBase == CGRect(x: -100, y: -170, width: 400, height: 300))
        let base = solidImage(width: 120, height: 80, color: CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
        var doc = AnnotationDocument(canvasSize: CGSize(width: 120, height: 80))
        // Expand 30 px left and 20 px down, still inside the display.
        doc.applyCrop(CGRect(x: -30, y: -20, width: 150, height: 100))
        let out = try #require(AnnotationRenderer.render(baseImage: base, document: doc, surroundings: surroundings))
        #expect(out.width == 150 && out.height == 100)
        let px = pixels(out)
        // Top-left of output is surrounding content, green.
        #expect(px[1] > 150 && px[0] < 80)

        // Expand beyond the display on the left: that area uses the backdrop, not surrounding pixels.
        doc.applyCrop(CGRect(x: -140, y: 0, width: 260, height: 80))
        doc.setCanvasFill(.transparent)
        let transparent = try #require(AnnotationRenderer.render(baseImage: base, document: doc, surroundings: surroundings))
        #expect(transparent.width == 260)
        let tp = pixels(transparent)
        #expect(tp[3] == 0)
        // Pixel that is still inside the display (document x = -120 -> output x = 20) is surrounding green.
        let inside = (10 * transparent.width + 50) * 4
        #expect(tp[inside + 3] == 255 && tp[inside + 1] > 150)
    }

    @Test func annotationsKeepPositionWhenCanvasExpandsLeft() throws {
        let base = solidImage(width: 100, height: 60, color: CGColor(gray: 1, alpha: 1))
        var doc = AnnotationDocument(canvasSize: CGSize(width: 100, height: 60))
        doc.addAnnotation(AnnotationItem(kind: .rectangle(rect: CGRect(x: 10, y: 10, width: 20, height: 20), cornerRadius: 0), color: .black, strokeWidth: 2))
        doc.applyCrop(CGRect(x: -40, y: 0, width: 140, height: 60))
        doc.setCanvasFill(.solid)
        let out = try #require(AnnotationRenderer.render(baseImage: base, document: doc, solidFill: .white))
        let px = pixels(out)
        // Rectangle left edge at document x=10 moves to output x=50. Row near its vertical middle.
        let row = out.height - 20
        func dark(_ x: Int) -> Bool { px[(row * out.width + x) * 4] < 90 }
        #expect(dark(50))
        #expect(!dark(44))
    }

    @Test func cropHandleResizeCanExtendOutward() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 80)
        let grown = CanvasExpansion.resize(rect, handle: .left, to: CGPoint(x: -25, y: 40))
        #expect(grown == CGRect(x: -25, y: 0, width: 125, height: 80))
        let corner = CanvasExpansion.resize(rect, handle: .topRight, to: CGPoint(x: 130, y: 110))
        #expect(corner == CGRect(x: 0, y: 0, width: 130, height: 110))
    }
}
