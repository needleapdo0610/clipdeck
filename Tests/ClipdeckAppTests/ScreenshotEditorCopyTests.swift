import AppKit
import Testing
@testable import ClipdeckApp
@testable import ClipdeckCore

@Suite("Screenshot editor copy commits")
@MainActor
struct ScreenshotEditorCopyTests {
    private func image() -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 24,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.cgImage!
    }

    private func makeEditor(commitsUnmodified: Bool, commits: @escaping (Data) -> Void) -> (AnnotationEditorWindowController, NSPasteboard) {
        _ = NSApplication.shared
        let board = NSPasteboard(name: NSPasteboard.Name("io.clipdeck.tests.copy.\(UUID().uuidString)"))
        board.clearContents()
        board.setString("before", forType: .string)
        let editor = AnnotationEditorWindowController.show(
            image: image(),
            title: "Screenshot",
            settings: { ScreenshotSettings() },
            onCommitClip: { data, _ in commits(data) },
            onOCRText: { _ in },
            commitsUnmodifiedCopy: commitsUnmodified,
            present: false
        )
        editor.copyPasteboard = board
        return (editor, board)
    }

    @Test func captureThenCloseLeavesNoClipAndPasteboardUntouched() {
        var commits = 0
        let (editor, board) = makeEditor(commitsUnmodified: true) { _ in commits += 1 }
        editor.closeForTesting()
        #expect(commits == 0)
        #expect(board.string(forType: .string) == "before")
        #expect(board.data(forType: .png) == nil)
    }

    @Test func captureThenCopyCommitsOnceAndWritesImage() {
        var commits: [Data] = []
        let (editor, board) = makeEditor(commitsUnmodified: true) { commits.append($0) }
        editor.copyForTesting()
        #expect(commits.count == 1)
        #expect(board.data(forType: .png) != nil)
        #expect(board.data(forType: .png) == commits.first)
    }

    @Test func captureEditThenCopyCommitsEditedImage() {
        var commits: [Data] = []
        let (editor, board) = makeEditor(commitsUnmodified: true) { commits.append($0) }
        let original = AnnotationRenderer.encodePNG(image())
        editor.rotateForTesting()
        editor.copyForTesting()
        #expect(commits.count == 1)
        #expect(commits.first != original)
        #expect(board.data(forType: .png) == commits.first)
    }

    @Test func failedCopyShowsNoCommitAndRestoresPasteboard() {
        var commits = 0
        let (editor, board) = makeEditor(commitsUnmodified: true) { _ in commits += 1 }
        editor.copyWriterForTesting = { _, _ in false }
        editor.copyForTesting()
        #expect(commits == 0)
        #expect(board.string(forType: .string) == "before")
        #expect(board.data(forType: .png) == nil)
        editor.closeForTesting()
    }

    @Test func editingExistingClipAndCopyingUnmodifiedDoesNotCommitAgain() {
        var commits = 0
        let (editor, board) = makeEditor(commitsUnmodified: false) { _ in commits += 1 }
        editor.copyForTesting()
        #expect(commits == 0)
        #expect(board.data(forType: .png) != nil)
    }
}
