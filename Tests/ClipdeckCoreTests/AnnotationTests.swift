import CoreGraphics
import Testing
@testable import ClipdeckCore

private func solidImage(width: Int = 40, height: Int = 30) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(AnnotationColor.white.cgColor); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    c.setFillColor(AnnotationColor.black.cgColor); c.fill(CGRect(x: 0, y: 0, width: width/2, height: height))
    return c.makeImage()!
}

@Test func annotationHistoryAndRuler() {
    var doc = AnnotationDocument(canvasSize: CGSize(width: 40, height: 30))
    let one = AnnotationItem(kind: .counter(center: CGPoint(x: 10, y: 10), number: doc.nextCounterNumber))
    doc.addAnnotation(one)
    let two = AnnotationItem(kind: .counter(center: CGPoint(x: 20, y: 10), number: doc.nextCounterNumber))
    doc.addAnnotation(two)
    #expect(doc.nextCounterNumber == 3)
    doc.undo(); #expect(doc.nextCounterNumber == 2 && doc.canRedo)
    doc.redo(); #expect(doc.nextCounterNumber == 3)
    doc.removeAnnotation(two.id); doc.undo(); #expect(doc.annotations.count == 2)
    doc.clearAll(); doc.undo(); #expect(doc.annotations.count == 2)
    #expect(doc.hitTest(point: CGPoint(x: 20, y: 10)) == two.id)
    let measure = PixelRuler.measure(from: .zero, to: CGPoint(x: 3, y: 4), scaleFactor: 2)
    #expect(measure.dx == 6 && measure.dy == 8 && measure.distance == 10)
}

@Test func cropRotateAndBackdrop() throws {
    let base = solidImage()
    var doc = AnnotationDocument(canvasSize: CGSize(width: 40, height: 30))
    doc.applyCrop(CGRect(x: 2, y: 3, width: 20, height: 10)); doc.rotateClockwise()
    let rotated = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    #expect(rotated.width == 10 && rotated.height == 20)
    doc.setBackdrop(BackdropConfig(enabled: true, padding: 5, cornerRadius: 0, shadowRadius: 0, preset: .cleanWhite))
    let image = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    #expect(image.width == 20 && image.height == 30)
    #expect(AnnotationRenderer.encodePNG(image) != nil)
    #expect(try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 1, y: 1))).r > 0.95)
}

@Test func annotationPixelEffects() throws {
    let base = solidImage()
    var doc = AnnotationDocument(canvasSize: CGSize(width: 40, height: 30))
    doc.addAnnotation(AnnotationItem(kind: .erase(rect: CGRect(x: 0, y: 0, width: 8, height: 8), fillColor: .red)))
    var image = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    let red = try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 3, y: 3)))
    #expect(red.r > 0.9 && red.g < 0.4)
    doc.addAnnotation(AnnotationItem(kind: .spotlight(rect: CGRect(x: 0, y: 0, width: 10, height: 10))))
    image = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    #expect(try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 35, y: 15))).r < 0.6)
    #expect(try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 3, y: 3))).r > 0.9)
    for kind in [AnnotationKind.blur(rect: CGRect(x: 10, y: 0, width: 20, height: 30), radius: 4), .pixelate(rect: CGRect(x: 10, y: 0, width: 20, height: 30), scale: 8)] {
        var effect = AnnotationDocument(canvasSize: CGSize(width: 40, height: 30)); effect.addAnnotation(AnnotationItem(kind: kind))
        let result = try #require(AnnotationRenderer.render(baseImage: base, document: effect))
        let avg = try #require(AnnotationRenderer.sampleAverageColor(in: result, in: CGRect(x: 16, y: 5, width: 8, height: 20)))
        #expect(avg.r > 0.1 && avg.r < 0.9)
    }
}
