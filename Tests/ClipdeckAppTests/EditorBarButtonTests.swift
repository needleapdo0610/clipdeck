import AppKit
import Testing
@testable import ClipdeckApp
@testable import ClipdeckCore

@MainActor
private func makeEditor() -> AnnotationEditorWindowController {
    _ = NSApplication.shared
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 24,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let editor = AnnotationEditorWindowController.show(
        image: rep.cgImage!, title: "Screenshot", settings: { ScreenshotSettings() },
        onCommitClip: { _, _ in }, onOCRText: { _ in }, commitsUnmodifiedCopy: false, present: false
    )
    editor.window?.contentView?.layoutSubtreeIfNeeded()
    return editor
}

@Suite("Editor toolbar buttons")
@MainActor
struct EditorBarButtonTests {
    private func buttons(in view: NSView) -> [EditorBarButton] {
        view.subviews.flatMap { ($0 as? EditorBarButton).map { [$0] } ?? buttons(in: $0) }
    }

    private func button(_ editor: AnnotationEditorWindowController, toolTip: String) -> EditorBarButton {
        buttons(in: editor.window!.contentView!).first { $0.toolTip == toolTip }!
    }

    /// Vertical extent, in points, of the pixels the button actually draws.
    private func inkRows(of button: EditorBarButton) -> ClosedRange<CGFloat>? {
        let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
        button.cacheDisplay(in: button.bounds, to: rep)
        let rows = (0..<rep.pixelsHigh).filter { y in
            (0..<rep.pixelsWide).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        let scale = CGFloat(rep.pixelsHigh) / button.bounds.height
        return CGFloat(first) / scale...CGFloat(last + 1) / scale
    }

    @Test func zoomOutAndZoomInShareOneSymbolConfigurationAndBaseline() throws {
        let editor = makeEditor()
        defer { editor.closeForTesting() }
        let minus = button(editor, toolTip: "Zoom out (⌘−)")
        let plus = button(editor, toolTip: "Zoom in (⌘+)")
        #expect(minus.symbolName == "minus" && plus.symbolName == "plus")
        #expect(minus.style == plus.style)
        #expect(minus.glyphConfiguration == plus.glyphConfiguration)
        #expect(minus.bounds.size == plus.bounds.size)

        let minusInk = try #require(inkRows(of: minus))
        let plusInk = try #require(inkRows(of: plus))
        #expect(minusInk.upperBound - minusInk.lowerBound <= 3, "zoom out must be a thin stroke, got \(minusInk)")
        let minusMid = (minusInk.lowerBound + minusInk.upperBound) / 2
        let plusMid = (plusInk.lowerBound + plusInk.upperBound) / 2
        #expect(abs(minusMid - plusMid) <= 0.5)
    }

    @Test func symbolsAreDrawnUprightInTheFlippedButton() throws {
        let button = EditorBarButton(style: .icon, symbol: "arrow.up", target: nil, action: nil)
        button.frame = NSRect(x: 0, y: 0, width: 30, height: 30)
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let widths = (0..<rep.pixelsHigh).map { y in (0..<rep.pixelsWide).filter { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }.count }
        let inked = widths.indices.filter { widths[$0] > 0 }
        let top = try #require(inked.first), bottom = try #require(inked.last)
        let quarter = max(1, (bottom - top) / 4)
        let topWidth = widths[top...(top + quarter)].max()!, bottomWidth = widths[(bottom - quarter)...bottom].max()!
        #expect(topWidth > bottomWidth * 2, "arrow.up must point up: head \(topWidth)px vs tail \(bottomWidth)px")
    }

    @Test func everyToolbarSymbolKeepsItsAspectRatioAndFitsItsButton() throws {
        let editor = makeEditor()
        defer { editor.closeForTesting() }
        let symbolButtons = buttons(in: editor.window!.contentView!).filter { $0.symbolName != nil }
        #expect(symbolButtons.count > 10)
        for button in symbolButtons {
            let image = try #require(button.symbolImage(), "missing SF Symbol \(button.symbolName!)")
            let rect = button.symbolRect(for: image, x: 0)
            #expect(rect.size == image.size, "\(button.symbolName!) is stretched")
            #expect(!button.symbolName!.contains(".fill"), "\(button.symbolName!) is filled among outline icons")
            #expect(image.size.width <= button.intrinsicContentSize.width && image.size.height <= button.intrinsicContentSize.height)
        }
    }

    @Test func hoverDoesNotMoveOrResizeButtons() {
        let editor = makeEditor()
        defer { editor.closeForTesting() }
        let root = editor.window!.contentView!
        let all = buttons(in: root)
        let before = all.map { ($0.frame, $0.intrinsicContentSize) }
        let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        for button in all { button.mouseEntered(with: event) }
        root.layoutSubtreeIfNeeded()
        for (button, (frame, size)) in zip(all, before) {
            #expect(button.frame == frame && button.intrinsicContentSize == size, "\(button.toolTip ?? button.title) moved on hover")
        }
    }
}

@Suite("Editor canvas padding row")
@MainActor
struct EditorPaddingRowTests {
    @Test func windowFrameToggleUsesTheSharedButtonAndTracksState() throws {
        let editor = makeEditor()
        defer { editor.closeForTesting() }
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        let views = all(editor.window!.contentView!)
        #expect(!views.contains { ($0 as? NSButton).map { !($0 is EditorBarButton) && $0.isBordered } ?? false },
                "editor chrome should not mix system bezels into the custom bars")
        let frame = try #require(views.compactMap { $0 as? EditorBarButton }.first { $0.toolTip == "Window frame" })
        #expect(!frame.isActive)
        #expect(frame.accessibilityRole() == .checkBox)
        #expect(frame.accessibilityValue() as? NSNumber == false)
        frame.performClick(nil)
        #expect(frame.isActive)
        #expect(frame.accessibilityValue() as? NSNumber == true)
        frame.performClick(nil)
        #expect(!frame.isActive)
    }
}
