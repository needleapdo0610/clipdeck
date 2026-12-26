import CoreGraphics
import Testing
@testable import ClipdeckCore

@Test func dragThresholdIgnoresClicksAndTinyMoves() {
    #expect(!AnnotationDragThreshold.isDrag(from: .zero, to: .zero))
    #expect(!AnnotationDragThreshold.isDrag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 12, y: 11)))
    #expect(AnnotationDragThreshold.isDrag(from: .zero, to: CGPoint(x: 4, y: 0)))
    #expect(AnnotationDragThreshold.isDrag(from: .zero, to: CGPoint(x: 3, y: 3)))
}

@Test func dragThresholdAppliesOnlyToDragDrawnTools() {
    let dragged: [AnnotationTool] = [.arrow, .line, .rectangle, .ellipse, .pixelate, .blur, .spotlight]
    for tool in AnnotationTool.allCases {
        #expect(AnnotationDragThreshold.requiresDrag(tool) == dragged.contains(tool))
    }
    #expect(AnnotationTool.pixelate.displayName == "Mosaic")
    #expect(AnnotationTool.counter.displayName == "Step")
}
