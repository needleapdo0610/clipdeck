import AppKit
import Testing
@testable import ClipdeckApp
@testable import ClipdeckCore

@Suite("Drawer layout regressions")
@MainActor
struct DrawerLayoutRegressionTests {
    private func makeImage(width: Int, height: Int, at url: URL) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: url)
    }

    @Test func windowHeightStays306AfterLayoutWithTallImageCard() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let imageURL = dir.appendingPathComponent("tall.png")
        try makeImage(width: 400, height: 240, at: imageURL)

        let store = try DatabaseStore(path: dir.appendingPathComponent("db.sqlite").path)
        _ = try store.insertOrBump(ClipItem(kind: .text, contentHash: "t", textContent: "hello", title: "hello"))
        _ = try store.insertOrBump(ClipItem(
            kind: .image, contentHash: "i", textContent: "", title: "tall",
            imagePath: imageURL.path, thumbnailPath: imageURL.path
        ))
        let monitor = ClipboardMonitor(store: store, settingsProvider: { ClipdeckSettings() })
        let drawer = DrawerPanelController(
            store: store,
            monitor: monitor,
            settingsProvider: { ClipdeckSettings() },
            onOpenSettings: {}
        )
        drawer.show()
        let content = drawer.glassViewForTesting.window?.contentView
        content?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        content?.layoutSubtreeIfNeeded()

        let frame = drawer.panelFrameForTesting
        #expect(frame.height == 306, "drawer window grew to \(frame.height)")
        if let visible = (drawer.glassViewForTesting.window?.screen ?? NSScreen.main)?.visibleFrame {
            #expect(frame.minY >= visible.minY, "drawer bottom \(frame.minY) is below visible \(visible.minY)")
        }
        drawer.dismiss(animated: false)
    }

    @Test func glassContentContainerMatchesGlassBoundsAfterResizeAndHover() {
        _ = NSApplication.shared
        let glass = GlassSurfaceView(cornerRadius: 20)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 306),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 306))
        window.contentView = host
        glass.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            glass.topAnchor.constraint(equalTo: host.topAnchor),
            glass.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        host.layoutSubtreeIfNeeded()

        for size in [NSSize(width: 1520, height: 306), NSSize(width: 1520, height: 334), NSSize(width: 1772, height: 306)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            glass.layoutSubtreeIfNeeded()
            let container = glass.contentContainer
            let inGlass = container.superview?.convert(container.frame, to: glass) ?? container.frame
            #expect(inGlass == glass.bounds, "content \(inGlass) != glass \(glass.bounds) at \(size)")
        }

        let before = glass.frame
        glass.updateTrackingAreas()
        host.layoutSubtreeIfNeeded()
        #expect(glass.frame == before)
        let container = glass.contentContainer
        let inGlass = container.superview?.convert(container.frame, to: glass) ?? container.frame
        #expect(inGlass == glass.bounds)
        window.orderOut(nil)
    }
}
