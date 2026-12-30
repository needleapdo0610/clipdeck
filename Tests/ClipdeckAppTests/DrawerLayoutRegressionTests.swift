import AppKit
import ImageIO
import UniformTypeIdentifiers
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

    @Test func windowHeightStays306WithEveryCardTypeAndCombination() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let imageURL = dir.appendingPathComponent("tall.png")
        try makeImage(width: 400, height: 1200, at: imageURL)
        let gifURL = dir.appendingPathComponent("animated.gif")
        let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: imageURL))?.cgImage)
        let destination = try #require(CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, bitmap, nil)
        #expect(CGImageDestinationFinalize(destination))

        let store = try DatabaseStore(path: dir.appendingPathComponent("db.sqlite").path)
        var locations: [String: String] = [:]
        let longURL = "https://developer.apple.com/documentation/swiftui/" + String(repeating: "layout-and-navigation/", count: 14) + "?platform=macos#overview"
        let longPath = "/tmp/" + String(repeating: "Long folder/Projects/", count: 12) + "notes.txt"
        let kinds: [(String, ClipKind)] = ClipKind.allCases.map { ($0.rawValue, $0) } + [("gif", .image)]
        var index = 0
        for (name, kind) in kinds {
            for combination in 0..<16 {
                let id = "\(name)-\(combination)"
                var text = "Text \(id)"
                switch kind {
                case .text: text = Array(repeating: "A long line of text for \(id).", count: 10).joined(separator: "\n")
                case .code: text = Array(repeating: "let value = \"\(id)\"", count: 10).joined(separator: "\n")
                case .link: text = longURL + id
                case .color: text = "#5E81AC"
                case .image: text = ""
                case .file: text = longPath
                }
                let media = name == "gif" ? gifURL.path : imageURL.path
                let date = Date(timeIntervalSince1970: 1_800_000_000 - Double(index))
                let item = ClipItem(
                    kind: kind, contentHash: id, textContent: text, title: "Card \(id)",
                    colorHex: kind == .color ? "#5E81AC" : nil,
                    imagePath: kind == .image ? media : nil,
                    thumbnailPath: kind == .image ? media : nil,
                    filePaths: kind == .file ? [longPath] : [],
                    ocrText: combination & 4 != 0 ? "Recognized text" : nil,
                    createdAt: date, updatedAt: date,
                    customTitle: combination & 1 != 0 ? "Custom title \(id)" : nil,
                    keywords: combination & 2 != 0 ? ["design", "layout"] : []
                )
                let inserted = try store.insertOrBump(item)
                if combination & 8 != 0 { locations[inserted.id] = "Work" }
                index += 1
            }
        }

        let monitor = ClipboardMonitor(store: store, settingsProvider: { ClipdeckSettings() })
        let drawer = DrawerPanelController(store: store, monitor: monitor, settingsProvider: { ClipdeckSettings() }, onOpenSettings: {})
        drawer.show()
        defer { drawer.dismiss(animated: false) }
        let content = try #require(drawer.glassViewForTesting.window?.contentView)

        func descendants(_ view: NSView) -> [NSView] {
            var result: [NSView] = []
            var pending = view.subviews
            while let next = pending.popLast() {
                result.append(next)
                pending.append(contentsOf: next.subviews)
            }
            return result
        }
        func settle() {
            content.layoutSubtreeIfNeeded()
            content.window?.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            content.layoutSubtreeIfNeeded()
        }
        settle()
        let scroll = try #require(descendants(content).compactMap { $0 as? NSScrollView }.first { scroll in
            descendants(scroll).contains { $0 is ClipCardSlotView }
        })
        func check(_ stage: String) {
            let frame = drawer.panelFrameForTesting
            #expect(frame.height == 306, "\(stage): drawer height \(frame.height)")
            if let visible = (content.window?.screen ?? NSScreen.main)?.visibleFrame {
                #expect(abs(frame.minY - (visible.minY + 14)) < 0.5, "\(stage): drawer bottom \(frame.minY), visible \(visible.minY)")
            }
        }
        check("open")

        var visited = Set<String>()
        // The drawer shows at most 80 clips, so load the remaining clips in a second pass.
        for pass in 0..<2 {
            let slots = descendants(scroll).compactMap { $0 as? ClipCardSlotView }.sorted { $0.frame.minX < $1.frame.minX }
            for slot in slots {
                scroll.contentView.scroll(to: NSPoint(x: max(0, min(slot.frame.minX - 16, scroll.documentView!.frame.width - scroll.contentView.bounds.width)), y: scroll.contentView.bounds.minY))
                scroll.reflectScrolledClipView(scroll.contentView)
                settle()
                guard let card = slot.card else {
                    Issue.record("Card did not load for slot \(slot.clipID)")
                    continue
                }
                visited.insert(card.item.contentHash)
                card.locationBadge = locations[card.item.id]
                let wasSelected = card.isSelected
                for state in ["rest", "hovered", "selected"] {
                    card.isSelected = state == "selected"
                    card.auditSetHovered(state == "hovered")
                    settle()
                    check("\(card.item.contentHash) \(state)")
                }
                card.auditSetHovered(false)
                card.isSelected = wasSelected
            }
            if pass == 0 {
                for slot in slots {
                    try store.deleteClip(id: slot.clipID)
                }
                drawer.reloadData()
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                settle()
                check("load remaining cards")
            }
        }
        #expect(visited.count == 112)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        settle()
        check("back to start")

        let filterColor = try store.insertOrBump(ClipItem(kind: .color, contentHash: "filter-color", textContent: "#739C78", title: "Filter color", colorHex: "#739C78"))
        drawer.reloadData()
        let suggestions = try #require(descendants(content).compactMap { $0 as? SearchSuggestionListView }.first)
        suggestions.onSelect?(.filter(.kind(.color)))
        drawer.reloadData()
        settle()
        let filtered = drawer.panelFrameForTesting
        #expect(filtered.height == 334, "filter bar: drawer height \(filtered.height)")
        if let visible = content.window?.screen?.visibleFrame {
            #expect(filtered.minY == visible.minY + 14)
        }
        let clear = try #require(descendants(content).compactMap { $0 as? NSButton }.first { $0.title == "Clear" })
        #expect(NSApp.sendAction(try #require(clear.action), to: clear.target, from: clear))
        drawer.reloadData()
        settle()
        check("filter bar hidden")
        try store.deleteClip(id: filterColor.id)

        let added = try store.insertOrBump(ClipItem(kind: .color, contentHash: "added", textContent: "#BF616A", title: "Added", colorHex: "#BF616A"))
        drawer.reloadData()
        settle()
        check("added card")
        try store.deleteClip(id: added.id)
        drawer.reloadData()
        settle()
        check("removed card")
    }

}
