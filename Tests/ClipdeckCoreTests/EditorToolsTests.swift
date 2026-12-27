import Foundation
import CoreGraphics
import Testing
@testable import ClipdeckCore

private func solid(width: Int, height: Int, color: AnnotationColor) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(color.cgColor)
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return c.makeImage()!
}

private func subjectImage() -> CGImage {
    let w = 320, h = 240
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.93, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.setFillColor(CGColor(red: 0.85, green: 0.15, blue: 0.12, alpha: 1))
    c.fillEllipse(in: CGRect(x: 90, y: 50, width: 140, height: 140))
    c.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.7, alpha: 1))
    c.fill(CGRect(x: 125, y: 85, width: 70, height: 70))
    return c.makeImage()!
}

@Test func freehandEraserStrokePaintsSampledBackground() throws {
    let base = solid(width: 80, height: 60, color: .white)
    var doc = AnnotationDocument(canvasSize: CGSize(width: 80, height: 60))
    doc.addAnnotation(AnnotationItem(kind: .eraserStroke(points: [CGPoint(x: 10, y: 30), CGPoint(x: 70, y: 30)], fillColor: .red), strokeWidth: AnnotationBrush.eraserWidth(forStroke: 3)))
    let image = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    let mid = try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 40, y: 30)))
    #expect(mid.r > 0.9 && mid.g < 0.4)
    let corner = try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 4, y: 4)))
    #expect(corner.g > 0.9)
    #expect(AnnotationBrush.eraserWidth(forStroke: 2) == 12)
    #expect(AnnotationBrush.eraserWidth(forStroke: 4) == 18)
    #expect(AnnotationBrush.eraserWidth(forStroke: 13) == 48)
    let sampled = AnnotationRenderer.localBackgroundColor(in: base, around: CGPoint(x: 40, y: 30))
    #expect(sampled.r > 0.95 && sampled.g > 0.95)
}

@Test func brushMosaicPixelatesAlongStrokeOnly() throws {
    let w = 120, h = 80
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for x in stride(from: 0, to: w, by: 2) {
        c.setFillColor((x / 2) % 2 == 0 ? AnnotationColor.black.cgColor : AnnotationColor.white.cgColor)
        c.fill(CGRect(x: x, y: 0, width: 2, height: h))
    }
    let base = c.makeImage()!
    var doc = AnnotationDocument(canvasSize: CGSize(width: w, height: h))
    doc.addAnnotation(AnnotationItem(kind: .mosaicBrush(points: [CGPoint(x: 20, y: 40), CGPoint(x: 100, y: 40)], scale: 16), strokeWidth: AnnotationBrush.mosaicWidth(forStroke: 3)))
    let image = try #require(AnnotationRenderer.render(baseImage: base, document: doc))
    let onStroke = try #require(AnnotationRenderer.sampleAverageColor(in: image, in: CGRect(x: 40, y: 34, width: 30, height: 12)))
    #expect(onStroke.r > 0.2 && onStroke.r < 0.8)
    let offStroke = try #require(AnnotationRenderer.sampleColor(in: image, at: CGPoint(x: 1, y: 2)))
    #expect(offStroke.r < 0.1 || offStroke.r > 0.9)
    #expect(AnnotationBrush.mosaicWidth(forStroke: 2) == 14)
    #expect(AnnotationBrush.mosaicWidth(forStroke: 13) == 52)
}

@Test func cutoutRegionMathPadsAndClamps() {
    let size = CGSize(width: 100, height: 80)
    let padded = SubjectCutout.paddedRegion(CGRect(x: 10, y: 10, width: 20, height: 20), padding: 8, imageSize: size)
    #expect(padded == CGRect(x: 2, y: 2, width: 36, height: 36))
    let edge = SubjectCutout.paddedRegion(CGRect(x: 0, y: 0, width: 10, height: 10), padding: 20, imageSize: size)
    #expect(edge.minX == 0 && edge.minY == 0)
    let click = SubjectCutout.paddedRegion(CGRect(x: 50, y: 40, width: 0, height: 0), padding: 4, imageSize: size)
    #expect(click.width > 20 && click.height > 20)
}

@Test func cutoutInstanceSelectionPrefersOverlapAndClick() {
    // 4x4 label map, row 0 is top. Instance 1 occupies bottom-left in bottom-left coordinates? We'll place label 1 at rows 2...3 (bottom) and columns 0...1.
    var labels = [UInt8](repeating: 0, count: 16)
    for row in 2...3 { for x in 0...1 { labels[row * 4 + x] = 1 } }
    for row in 0...1 { for x in 2...3 { labels[row * 4 + x] = 2 } }
    let box = SubjectCutout.instances(in: labels, width: 4, height: 4, selection: CGRect(x: 0, y: 0, width: 2, height: 2), click: false)
    #expect(box == IndexSet(integer: 1))
    let top = SubjectCutout.instances(in: labels, width: 4, height: 4, selection: CGRect(x: 2, y: 2, width: 2, height: 2), click: false)
    #expect(top == IndexSet(integer: 2))
    let click = SubjectCutout.instances(in: labels, width: 4, height: 4, selection: CGRect(x: 3, y: 3, width: 0, height: 0), click: true)
    #expect(click == IndexSet(integer: 2))
}

@Test func smartCutoutExtractsSyntheticSubject() throws {
    let image = subjectImage()
    let result = SubjectCutout.extract(from: image, selection: CGRect(x: 80, y: 40, width: 160, height: 160), click: false)
    let cutout = try #require(result)
    #expect(cutout.image.width < image.width || cutout.image.height < image.height)
    #expect(cutout.image.width > 40 && cutout.image.height > 40)
    let corner = try #require(AnnotationRenderer.sampleColor(in: cutout.image, at: CGPoint(x: 0, y: 0)))
    let center = try #require(AnnotationRenderer.sampleColor(in: cutout.image, at: CGPoint(x: cutout.image.width / 2, y: cutout.image.height / 2)))
    #expect(center.a > 0.5)
    #expect(corner.a < 0.5 || cutout.bounds.width < CGFloat(image.width))
}

@Test func commandCCopiesAndClosesUnlessTextIsSelected() {
    #expect(EditorCopyCommand.action(isEditingText: false, selectedTextLength: 0, hasCutout: false) == .copyImageAndClose)
    #expect(EditorCopyCommand.action(isEditingText: true, selectedTextLength: 4, hasCutout: false) == .copySelectedText)
    #expect(EditorCopyCommand.action(isEditingText: true, selectedTextLength: 0, hasCutout: false) == .copyImageAndClose)
    #expect(EditorCopyCommand.action(isEditingText: false, selectedTextLength: 0, hasCutout: true) == .copyCutoutAndClose)
}

@Test func commandCMatchesPhysicalCKeyForNonLatinInputSources() {
    // Zhuyin reports "ㄏ" for the C key, so matching must fall back to key code 8.
    #expect(EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "ㄏ", command: true))
    #expect(EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "c", command: true))
    #expect(EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "C", command: true))
    #expect(EditorCopyCommand.isCopyShortcut(keyCode: 0, charactersIgnoringModifiers: "c", command: true))
    #expect(!EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "ㄏ", command: false))
    #expect(!EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "ㄏ", command: true, shift: true))
    #expect(!EditorCopyCommand.isCopyShortcut(keyCode: 8, charactersIgnoringModifiers: "ㄏ", command: true, option: true))
    #expect(!EditorCopyCommand.isCopyShortcut(keyCode: 9, charactersIgnoringModifiers: "v", command: true))
}

@Test func replacingBaseIsUndoable() {
    var doc = AnnotationDocument(canvasSize: CGSize(width: 40, height: 30))
    doc.addAnnotation(AnnotationItem(kind: .pen(points: [CGPoint(x: 1, y: 1), CGPoint(x: 4, y: 4)])))
    doc.replaceBase(index: 1, canvasSize: CGSize(width: 12, height: 10))
    #expect(doc.baseIndex == 1 && doc.annotations.isEmpty && doc.canvasSize == CGSize(width: 12, height: 10))
    doc.undo()
    #expect(doc.baseIndex == 0 && doc.annotations.count == 1)
}
