import CoreGraphics
import Foundation
import Testing
@testable import ClipdeckCore

@Test func selectionGeometryAndHistory() throws {
    let rect = AnnotationItem(kind: .rectangle(rect: CGRect(x: 10, y: 20, width: 30, height: 40), cornerRadius: 8))
    var doc = AnnotationDocument(canvasSize: CGSize(width: 200, height: 200), annotations: [rect])
    #expect(doc.hitTest(point: CGPoint(x: 15, y: 25)) == rect.id)
    #expect(AnnotationGeometry.bounds(of: rect) == CGRect(x: 10, y: 20, width: 30, height: 40))
    #expect(AnnotationGeometry.hitHandle(of: rect, point: CGPoint(x: 40, y: 60), tolerance: 2) == .topRight)
    let moved = AnnotationGeometry.translated(rect, by: CGPoint(x: 5, y: -10))
    #expect(AnnotationGeometry.bounds(of: moved) == CGRect(x: 15, y: 10, width: 30, height: 40))
    let resized = AnnotationGeometry.resized(rect, handle: .topRight, to: CGPoint(x: 70, y: 100))
    #expect(AnnotationGeometry.bounds(of: resized) == CGRect(x: 10, y: 20, width: 60, height: 80))
    doc.updateAnnotation(moved); doc.undo(); #expect(doc.annotations == [rect]); doc.redo(); #expect(doc.annotations == [moved])
    doc.removeAnnotation(rect.id); #expect(doc.annotations.isEmpty); doc.undo(); #expect(doc.annotations == [moved])
}

@Test func selectionEndpointAndStrokeScaling() {
    let arrow = AnnotationItem(kind: .arrow(start: .zero, end: CGPoint(x: 10, y: 10)))
    let changed = AnnotationGeometry.resized(arrow, handle: .start, to: CGPoint(x: 4, y: 5))
    #expect(changed.kind == .arrow(start: CGPoint(x: 4, y: 5), end: CGPoint(x: 10, y: 10)))
    let stroke = AnnotationItem(kind: .pen(points: [.zero, CGPoint(x: 10, y: 10)]), strokeWidth: 0)
    let scaled = AnnotationGeometry.resized(stroke, handle: .topRight, to: CGPoint(x: 20, y: 30))
    #expect(scaled.kind == .pen(points: [.zero, CGPoint(x: 20, y: 30)]))
}

@Test func panClampEscapeAndHints() {
    #expect(AnnotationPan.clamp(CGPoint(x: 100, y: -100), imageSize: CGSize(width: 200, height: 80), viewSize: CGSize(width: 100, height: 100)) == CGPoint(x: 50, y: 0))
    #expect(EditorEscapeCommand.action(isEditingText: true, hasCutout: true) == .cancelText)
    #expect(EditorEscapeCommand.action(isEditingText: false, hasCutout: true) == .cancelCutout)
    #expect(EditorEscapeCommand.action(isEditingText: false, hasCutout: false) == .closeWindow)
    #expect(AnnotationTool.select.shortcutHint == "V")
    #expect(AnnotationTool.pan.shortcutHint == "H")
}

@Test func editorOpensWithSelectTool() {
        #expect(AnnotationTool.editorDefault == .select)
    }
    @Test func escapeClosesOCRPreviewBeforeWindow() {
        #expect(EditorEscapeCommand.action(isEditingText: false, hasCutout: false, ocrPreviewVisible: true) == .closeOCRPreview)
        #expect(EditorEscapeCommand.action(isEditingText: false, hasCutout: true, ocrPreviewVisible: true) == .cancelCutout)
        #expect(EditorEscapeCommand.action(isEditingText: false, hasCutout: false, ocrPreviewVisible: false) == .closeWindow)
    }
    @Test func ocrPreviewPartialCopy() {
        let text = "Hello 世界\nSecond line"
        #expect(OCRPreviewCopy.selectedText(in: text, range: NSRange(location: 6, length: 2)) == "世界")
        #expect(OCRPreviewCopy.selectedText(in: text, range: NSRange(location: 0, length: 5)) == "Hello")
        #expect(OCRPreviewCopy.selectedText(in: text, range: NSRange(location: 3, length: 0)) == nil)
        #expect(OCRPreviewCopy.selectedText(in: text, range: NSRange(location: 4, length: 99)) == nil)
    }
