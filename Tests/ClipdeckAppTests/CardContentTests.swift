import AppKit
import Testing
@testable import ClipdeckApp
@testable import ClipdeckCore

@Suite("Unified card content and alignment")
@MainActor
struct CardContentTests {
    private func descendants(of view: NSView) -> [NSView] {
        var result: [NSView] = []
        var pending = view.subviews
        while !pending.isEmpty {
            let next = pending.removeFirst()
            result.append(next)
            pending.append(contentsOf: next.subviews)
        }
        return result
    }

    private func window(for card: ClipCardView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: ClipCardView.cardSize),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.contentView = card
        card.frame = NSRect(origin: .zero, size: ClipCardView.cardSize)
        card.layoutSubtreeIfNeeded()
        card.layoutSubtreeIfNeeded()
        return window
    }

    @Test func linksKeepTheirOriginalURLsAndTailTruncateOnlyWhenNeeded() throws {
        _ = NSApplication.shared
        let short = "https://swift.org"
        let medium = "https://www.example.com/articles/2026/designing-consistent-clipboard-cards?ref=newsletter"
        let long = "https://example.com/" + String(repeating: "section/", count: 38) + "?q=a%20b&x=1#part"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try DatabaseStore(path: dir.appendingPathComponent("db.sqlite").path)
        let monitor = ClipboardMonitor(store: store, settingsProvider: { ClipdeckSettings() })
        let drawer = DrawerPanelController(store: store, monitor: monitor, settingsProvider: { ClipdeckSettings() }, onOpenSettings: {})
        let board = NSPasteboard(name: NSPasteboard.Name("io.clipdeck.tests.links.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        for url in [short, medium, long] {
            for title in [nil, "Saved link"] as [String?] {
                let item = try store.insertOrBump(ClipItem(
                    kind: .link, contentHash: url + (title ?? ""), textContent: url, title: url, customTitle: title
                ))
                for plain in [false, true] {
                    drawer.copyItem(item, plainText: plain, pasteboard: board)
                    #expect(board.string(forType: .string) == url)
                }

                let card = ClipCardView(item: item, index: 0, isSelected: false, maskSecrets: false)
                let host = window(for: card)
                let fields = descendants(of: card).compactMap { $0 as? NSTextField }
                let link = try #require(fields.first { $0.toolTip == url })
                #expect(link.lineBreakMode == .byCharWrapping)
                if url == long {
                    #expect(link.stringValue.hasSuffix("…"))
                    #expect(url.hasPrefix(String(link.stringValue.dropLast())))
                } else {
                    #expect(link.stringValue == url)
                }
                #expect(item.textContent == url)
                host.contentView = nil
            }
        }
    }

    @Test func longFilePathsUseTheAvailableLinesAndKeepTheirTooltip() throws {
        _ = NSApplication.shared
        let medium = "/Users/Shared/Documents/Projects/Planning/Interview Summary.txt"
        let long = "/Users/Shared/" + String(repeating: "Archive/", count: 30) + "Summary.txt"
        for path in [medium, long] {
            let item = ClipItem(kind: .file, contentHash: path, textContent: path, title: "Summary.txt", filePaths: [path])
            let card = ClipCardView(item: item, index: 0, isSelected: false, maskSecrets: false)
            let host = window(for: card)
            let field = try #require(descendants(of: card).compactMap { $0 as? NSTextField }.first { $0.toolTip == path })
            if path == medium {
                #expect(field.stringValue == path)
            } else {
                #expect(field.stringValue.hasSuffix("…"))
                #expect(path.hasPrefix(String(field.stringValue.dropLast())))
            }
            host.contentView = nil
        }
    }

    @Test func everyCardTypeAlignsItsHeaderIconAndFooter() throws {
        _ = NSApplication.shared
        let kinds: [ClipKind] = [.text, .code, .link, .image, .file, .color]
        for kind in kinds {
            for pinned in [false, true] {
                let item = ClipItem(
                    kind: kind, contentHash: kind.rawValue, textContent: kind == .code || kind == .text ? String(repeating: "let value = 1234567890\n", count: 10) : "#336699", title: "Sample",
                    subtitle: kind == .image ? "PNG · 12.0 KB" : "",
                    imagePath: kind == .image ? "missing.gif" : nil,
                    filePaths: kind == .file ? ["/Shared/Sample.txt"] : [],
                    byteSize: 1200,
                    pinboardIDs: pinned ? ["board"] : []
                )
                let card = ClipCardView(item: item, index: 0, isSelected: true, maskSecrets: false)
                let host = window(for: card)
                let views = descendants(of: card)
                let time = try #require(views.compactMap { $0 as? NSTextField }.first { $0.stringValue == "now" })
                let header = try #require(time.superview?.superview)
                let icon = try #require(header.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSImageView }.first {
                    $0.superview is NSStackView == false
                })

                func aligned(_ view: NSView) -> NSRect {
                    let parent = view.superview!
                    return parent.convert(view.alignmentRect(forFrame: view.frame), to: card)
                }

                #expect(abs(aligned(icon).minX - 12) < 0.5, "\(kind) header icon")
                let actions = views.compactMap { $0 as? CardActionButton }
                let firstAction = try #require(actions.first)
                let footer = try #require(firstAction.superview?.superview)
                if kind == .link {
                    _ = try #require(header.subviews.flatMap { $0.subviews }.compactMap { $0 as? FaviconView }.first)
                } else {
                    let footerLabel = try #require(footer.subviews.compactMap { $0 as? NSTextField }.first {
                        $0.stringValue == item.statsSummary
                    })
                    let start: NSView
                    if pinned {
                        start = try #require(footer.subviews.first { $0 is NSImageView })
                    } else {
                        start = footerLabel
                    }
                    #expect(abs(aligned(start).minX - 12) < 0.5, "\(kind) pinned=\(pinned) footer")
                    let actionsStart = actions.map { aligned($0).minX }.min()!
                    #expect(aligned(footerLabel).maxX <= actionsStart, "\(kind) footer overlaps actions")
                    #expect(aligned(footerLabel).width + 0.5 >= ceil(footerLabel.attributedStringValue.size().width), "\(kind) pinned=\(pinned) footer metadata is truncated")
                    card.auditSetHovered(true)
                    card.layoutSubtreeIfNeeded()
                    #expect(abs(aligned(start).minX - 12) < 0.5)
                }
                host.contentView = nil
            }
        }
    }

    @Test func smallImagesStaySmallBetweenTheHeaderAndFooter() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-small-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        let image = NSImage(contentsOf: url)!
        MediaCache.shared.storeThumbnail(image, forPath: url.path)
        let item = ClipItem(kind: .image, contentHash: "small", textContent: "Image", title: "Image", imagePath: url.path)
        let card = ClipCardView(item: item, index: 0, isSelected: false, maskSecrets: false)
        let host = window(for: card)
        card.layoutSubtreeIfNeeded()
        let picture = try #require(descendants(of: card).compactMap { $0 as? NSImageView }.first { $0.image === image })
        #expect(picture.frame.width == 64)
        #expect(picture.frame.height == 64)
        host.contentView = nil
    }
}
