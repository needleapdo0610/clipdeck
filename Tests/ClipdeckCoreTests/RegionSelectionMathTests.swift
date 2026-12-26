import Foundation
import Testing
@testable import ClipdeckCore

@Suite struct RegionSelectionMathTests {
    let size = CGSize(width: 200, height: 100)
    @Test func zoomAndClamping() {
        #expect(RegionZoomLevel.x1.next().next().next() == .x1)
        #expect(RegionZoomLevel.x4.label == "4×")
        #expect(RegionSelectionMath.visibleSourceRect(viewportSize: size, zoomCenter: .zero, zoom: .x2) == CGRect(x: 0, y: 0, width: 100, height: 50))
        #expect(RegionSelectionMath.visibleSourceRect(viewportSize: size, zoomCenter: CGPoint(x: 200, y: 100), zoom: .x4) == CGRect(x: 150, y: 75, width: 50, height: 25))
        #expect(RegionSelectionMath.visibleSourceRect(viewportSize: size, zoomCenter: CGPoint(x: 100, y: 0), zoom: .x2) == CGRect(x: 50, y: 0, width: 100, height: 50))
        #expect(RegionSelectionMath.visibleSourceRect(viewportSize: size, zoomCenter: .zero, zoom: .x1) == CGRect(origin: .zero, size: size))
    }
    @Test func roundTrip() {
        for zoom in RegionZoomLevel.allCases { for point in [CGPoint.zero, CGPoint(x: 99, y: 34), CGPoint(x: 200, y: 100)] {
            let screen = RegionSelectionMath.viewToScreen(point: point, viewportSize: size, zoomCenter: CGPoint(x: 100, y: 50), zoom: zoom)
            #expect(RegionSelectionMath.screenToView(point: screen, viewportSize: size, zoomCenter: CGPoint(x: 100, y: 50), zoom: zoom) == point)
        } }
    }
    @Test func nudgeAndSelection() {
        let bounds = CGRect(origin: .zero, size: size); var state = RegionSelectionState(cursorPoint: CGPoint(x: 10, y: 10))
        state.nudge(direction: .up, largeStep: false, scaleFactor: 2, bounds: bounds); #expect(state.cursorPoint == CGPoint(x: 10, y: 10.5))
        state.beginSelection(atScreenPoint: state.cursorPoint, bounds: bounds); state.toggleZoom(bounds: bounds)
        state.nudge(direction: .right, largeStep: true, scaleFactor: 2, bounds: bounds); #expect(state.activePoint == CGPoint(x: 15, y: 10.5)); #expect(state.zoomCenter == state.activePoint)
        state.finishDrag(); state.nudge(direction: .down, largeStep: true, scaleFactor: 2, bounds: bounds)
        #expect(state.selectionRect == CGRect(x: 10, y: 5.5, width: 5, height: 5)); #expect(state.pixelDimensions(scaleFactor: 2).width == 10)
        state.nudge(direction: .left, largeStep: true, scaleFactor: 1, bounds: bounds); #expect(state.cursorPoint.x == 5)
    }
    @Test func boundsAndCursorUpdates() {
        let bounds = CGRect(origin: .zero, size: size)
        var state = RegionSelectionState(cursorPoint: CGPoint(x: 0, y: 100))
        state.nudge(direction: .left, largeStep: true, scaleFactor: 2, bounds: bounds)
        state.nudge(direction: .up, largeStep: false, scaleFactor: 2, bounds: bounds)
        #expect(state.cursorPoint == CGPoint(x: 0, y: 100))
        state.beginSelection(atScreenPoint: CGPoint(x: 20, y: 20), bounds: bounds)
        state.moveCursor(toScreenPoint: CGPoint(x: 250, y: -10), bounds: bounds)
        #expect(state.activePoint == CGPoint(x: 200, y: 0))
        state.finishDrag(); state.moveCursor(toScreenPoint: CGPoint(x: 30, y: 40), bounds: bounds)
        #expect(state.selectionRect == CGRect(x: 20, y: 20, width: 10, height: 20))
        #expect(state.pixelDimensions(scaleFactor: 2).height == 40)
    }
    @Test func crop() {
        #expect(RegionSelectionMath.cropPixelRect(selectionInPoints: CGRect(x: 10, y: 20, width: 30, height: 40), screenSizeInPoints: size, imagePixelSize: CGSize(width: 400, height: 200)) == CGRect(x: 20, y: 80, width: 60, height: 80))
        #expect(RegionSelectionMath.cropPixelRect(selectionInPoints: CGRect(x: -10, y: 80, width: 30, height: 40), screenSizeInPoints: size, imagePixelSize: CGSize(width: 400, height: 200)) == CGRect(x: 0, y: 0, width: 40, height: 40))
    }
    @Test func plainClickCancelsAndDragConfirms() {
        let start = CGPoint(x: 50, y: 50)
        #expect(RegionSelectionMath.dragRelease(from: start, to: start) == .cancel)
        #expect(RegionSelectionMath.dragRelease(from: start, to: CGPoint(x: 52, y: 51)) == .cancel)
        #expect(RegionSelectionMath.dragRelease(from: start, to: CGPoint(x: 54, y: 50)) == .cancel)
        #expect(RegionSelectionMath.dragRelease(from: start, to: CGPoint(x: 55, y: 50)) == .confirm)
        #expect(RegionSelectionMath.dragRelease(from: start, to: CGPoint(x: 10, y: 90)) == .confirm)
    }
}
