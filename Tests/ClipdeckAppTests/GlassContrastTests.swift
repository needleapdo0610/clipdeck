import AppKit
import Testing
@testable import ClipdeckApp
@testable import ClipdeckCore

/// Glass text must keep WCAG 4.5:1 and icons 3:1 on native glass and every pill fill above it.
@Suite("Glass text contrast")
@MainActor
struct GlassContrastTests {
    private struct RGB { var r, g, b: CGFloat }

    private func resolve(_ color: NSColor, _ appearance: NSAppearance) -> (rgb: RGB, alpha: CGFloat) {
        var resolved = NSColor.clear
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB)! }
        return (RGB(r: resolved.redComponent * 255, g: resolved.greenComponent * 255, b: resolved.blueComponent * 255), resolved.alphaComponent)
    }

    private func over(_ top: NSColor, _ bottom: RGB, _ appearance: NSAppearance) -> RGB {
        let (color, alpha) = resolve(top, appearance)
        return RGB(r: color.r * alpha + bottom.r * (1 - alpha), g: color.g * alpha + bottom.g * (1 - alpha), b: color.b * alpha + bottom.b * (1 - alpha))
    }

    private func luminance(_ c: RGB) -> CGFloat {
        let linear = [c.r, c.g, c.b].map { value -> CGFloat in
            let s = value / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func contrast(_ a: RGB, _ b: RGB) -> CGFloat {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Native glass beneath the scrim, derived from drawer captures over pure white (dark) and pure black (light).
    @Test func glassForegroundReadsOnScrimOverExtremeBackdrops() {
        let backdropByAppearance: [(NSAppearance.Name, RGB)] = [
            (.darkAqua, RGB(r: 115, g: 115, b: 115)),
            (.aqua, RGB(r: 131, g: 131, b: 131))
        ]
        let fillStacks: [(String, [NSColor], CGFloat)] = [
            ("footer, count and Quick Preview title on glass", [], 4.5),
            ("search text, placeholder and chip label", [NordTheme.pillContainerFill], 4.5),
            ("hovered chip label", [NordTheme.pillContainerFill, NordTheme.pillHoverFill], 4.5),
            ("selected chip label", [NordTheme.pillContainerFill, NordTheme.pillActiveFill], 4.5),
            ("drop-targeted chip label", [NordTheme.pillContainerFill, NordTheme.appleBlue.withAlphaComponent(0.24)], 4.5),
            ("selected pill on glass", [NordTheme.pillActiveFill], 4.5),
            ("round button and search icon", [NordTheme.pillContainerFill], 3.0),
            ("hovered round button icon", [NordTheme.pillActiveFill], 3.0),
            ("hovered clear-search icon", [NordTheme.pillContainerFill, NordTheme.pillActiveFill], 3.0)
        ]
        for (name, backdrop) in backdropByAppearance {
            let appearance = NSAppearance(named: name)!
            let foreground = resolve(NordTheme.glassForeground, appearance).rgb
            let surface = over(NordTheme.backdropScrim, backdrop, appearance)
            for (area, fills, minimum) in fillStacks {
                var background = surface
                for fill in fills {
                    background = over(fill, background, appearance)
                }
                let ratio = contrast(foreground, background)
                #expect(ratio >= minimum, "\(name.rawValue) \(area): \(ratio)")
            }
            let searchPill = over(NordTheme.pillContainerFill, surface, appearance)
            let placeholder = over(NordTheme.glassPlaceholder, searchPill, appearance)
            #expect(contrast(placeholder, searchPill) >= 4.5, "\(name.rawValue) search placeholder")
            // Other glass panels place secondary text directly on the scrim.
            let secondary = over(NordTheme.secondaryText, surface, appearance)
            #expect(contrast(secondary, surface) >= 4.5, "\(name.rawValue) secondary text on glass")
            let solid = resolve(NordTheme.solidFallbackWindow, appearance).rgb
            #expect(contrast(foreground, solid) >= 4.5, "\(name.rawValue) Reduce Transparency fallback")
        }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    /// Checks every label (4.5:1) and tinted icon (3:1) under `root` against the layer fills between it and `root`,
    /// stacked on `backdrop`. Resolves each colour under the view's own effective appearance, as AppKit draws it.
    /// Returns each checked view's contrast, keyed by its text or symbol description.
    @discardableResult
    private func expectReadable(_ root: NSView, over backdrop: RGB, _ context: String) -> [String: CGFloat] {
        var ratios: [String: CGFloat] = [:]
        for view in descendants(of: root) {
            var foreground: NSColor?
            var minimum: CGFloat = 4.5
            if let field = view as? NSTextField, !field.stringValue.isEmpty {
                let attributed = field.attributedStringValue
                foreground = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? field.textColor
            } else if let image = view as? NSImageView, let tint = image.contentTintColor {
                foreground = tint
                minimum = 3.0
            }
            guard let foreground else { continue }

            var fills: [CGColor] = []
            var ancestor: NSView? = view
            while let current = ancestor, current !== root {
                if let fill = current.layer?.backgroundColor { fills.append(fill) }
                ancestor = current.superview
            }
            var background = backdrop
            for fill in fills.reversed() {
                background = over(NSColor(cgColor: fill)!, background, view.effectiveAppearance)
            }
            let text = over(foreground, background, view.effectiveAppearance)
            let ratio = contrast(text, background)
            let label = (view as? NSTextField)?.stringValue ?? (view as? NSImageView)?.image?.accessibilityDescription ?? "icon"
            #expect(ratio >= minimum, "\(context) '\(label)': \(ratio)")
            ratios[label] = ratio
        }
        #expect(!ratios.isEmpty, "\(context): nothing checked")
        return ratios
    }

    private func hostWindow(_ appearance: NSAppearance.Name, _ view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: ClipCardView.cardSize), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        return window
    }

    /// Image and GIF cards float their header, footer, keyword chips and OCR pill on the image itself.
    /// A white screenshot is the worst case for the dark strips; a black image checks nothing went dark-on-dark.
    @Test func imageCardChromeReadsOverWhiteAndBlackImages() {
        _ = NSApplication.shared
        let backdrops = [("white image", RGB(r: 255, g: 255, b: 255)), ("black image", RGB(r: 0, g: 0, b: 0))]
        for path in ["missing.png", "missing.gif"] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                var ratiosByTitle: [String: [String: [String: CGFloat]]] = [:]
                for customTitle in [nil, "Receipt"] as [String?] {
                    let item = ClipItem(
                        kind: .image, contentHash: path, textContent: "", title: "shot", imagePath: path,
                        ocrText: "Total 42", pinboardIDs: ["board"], customTitle: customTitle, keywords: ["invoice", "q4"]
                    )
                    let card = ClipCardView(item: item, index: 0, isSelected: false, maskSecrets: false)
                    card.locationBadge = "History"
                    card.showsAddTitleAffordance = true
                    let window = hostWindow(appearance, card)
                    for (name, backdrop) in backdrops {
                        let context = "\(appearance.rawValue) \(path) title=\(customTitle ?? "none") on \(name)"
                        ratiosByTitle[customTitle ?? "none", default: [:]][name] = expectReadable(card, over: backdrop, context)
                    }
                    window.contentView = nil
                }
                // Secondary still reads as secondary on the same strip: primary title > secondary type label > muted time.
                let typeLabel = path.hasSuffix(".gif") ? "GIF" : "IMAGE"
                for (name, _) in backdrops {
                    let primary = ratiosByTitle["Receipt"]?[name]?["Receipt"] ?? 0
                    let secondary = ratiosByTitle["none"]?[name]?[typeLabel] ?? 0
                    let muted = ratiosByTitle["none"]?[name]?["now"] ?? 0
                    #expect(primary > secondary && secondary > muted, "\(appearance.rawValue) \(path) on \(name) hierarchy \(primary) \(secondary) \(muted)")
                }
            }
        }
    }

    /// Layer colours are resolved once per call, so pills must re-resolve when the card's appearance changes
    /// or the card is reattached; pills on image strips must stay dark whatever the card's appearance.
    @Test func cardPillLayersFollowAppearanceChangesAndReuse() {
        _ = NSApplication.shared
        func shortcutPill(_ card: ClipCardView) -> NSView {
            descendants(of: card).first { ($0 as? NSTextField)?.stringValue == "⌘1" }!.superview!
        }
        func expectPillMatches(_ card: ClipCardView, _ expected: NSAppearance.Name, _ context: String) {
            let pill = shortcutPill(card)
            #expect(pill.effectiveAppearance.name == expected, "\(context) pill appearance \(pill.effectiveAppearance.name.rawValue)")
            let fill = resolve(NordTheme.badgeFill, NSAppearance(named: expected)!)
            let actual = NSColor(cgColor: pill.layer!.backgroundColor!)!.usingColorSpace(.sRGB)!
            #expect(abs(actual.redComponent * 255 - fill.rgb.r) < 1 && abs(actual.alphaComponent - fill.alpha) < 0.01, "\(context) pill fill \(actual) vs \(fill)")
        }

        let text = ClipCardView(item: ClipItem(kind: .text, contentHash: "t", textContent: "hello", title: "hello"), index: 0, isSelected: false, maskSecrets: false)
        let image = ClipCardView(item: ClipItem(kind: .image, contentHash: "i", textContent: "", title: "shot", imagePath: "missing.png"), index: 0, isSelected: false, maskSecrets: false)
        for card in [text, image] {
            let firstSlot = ClipCardSlotView(clipID: "a")
            let window = hostWindow(.aqua, firstSlot)
            firstSlot.attach(card)
            let stripName: (NSAppearance.Name) -> NSAppearance.Name = { card === image ? .darkAqua : $0 }
            expectPillMatches(card, stripName(.aqua), "light")

            window.appearance = NSAppearance(named: .darkAqua)
            expectPillMatches(card, stripName(.darkAqua), "after switching to dark")

            let secondSlot = ClipCardSlotView(clipID: "b")
            let otherWindow = hostWindow(.aqua, secondSlot)
            firstSlot.detach()
            secondSlot.attach(card)
            expectPillMatches(card, stripName(.aqua), "reattached in a light window")
            expectReadable(card, over: RGB(r: 255, g: 255, b: 255), "reattached \(card.item.kind)")
            window.contentView = nil
            otherWindow.contentView = nil
        }
    }

    @Test func searchSuggestionListReadsInBothAppearances() {
        _ = NSApplication.shared
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let list = SearchSuggestionListView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
            list.update(entries: [.filter(.kind(.image)), .recent("invoice")])
            let window = hostWindow(appearance, list)
            let listFill = over(NSColor(cgColor: list.layer!.backgroundColor!)!, RGB(r: 255, g: 255, b: 255), list.effectiveAppearance)
            expectReadable(list, over: listFill, "\(appearance.rawValue) suggestions")
            window.contentView = nil
        }
    }

    @Test func glassContentAlwaysHasABackingFill() {
        _ = NSApplication.shared
        let glass = GlassSurfaceView(cornerRadius: 20)
        let alpha = glass.contentContainer.layer?.backgroundColor?.alpha ?? 0
        let scrimAlpha = resolve(NordTheme.backdropScrim, glass.effectiveAppearance).alpha
        #expect(alpha >= scrimAlpha, "glass content is see-through (alpha \(alpha)), so text contrast follows the wallpaper")
    }
}
