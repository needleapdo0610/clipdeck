import AppKit
import Testing
@testable import ClipdeckApp

/// Worst-case backdrops: the glass gives no credit, so dark mode sits on pure white and light mode on pure black.
/// glassForeground must keep WCAG 4.5:1 text and 3:1 icons on the scrim and on every pill fill stacked above it.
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

    @Test func glassForegroundReadsOnScrimOverExtremeBackdrops() {
        let backdropByAppearance: [(NSAppearance.Name, RGB)] = [
            (.darkAqua, RGB(r: 255, g: 255, b: 255)),
            (.aqua, RGB(r: 0, g: 0, b: 0))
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
            let solid = resolve(NordTheme.solidFallbackWindow, appearance).rgb
            #expect(contrast(foreground, solid) >= 4.5, "\(name.rawValue) Reduce Transparency fallback")
        }
    }

    /// Glass pixels captured from the drawer over a bright orange and grey wallpaper, before the scrim.
    /// Secondary and muted text on the other glass panels must keep 4.5:1 there, on the glass and on a chip fill.
    @Test func secondaryAndMutedTextReadOnCapturedWallpapers() {
        let capturedGlassByAppearance: [(NSAppearance.Name, [RGB])] = [
            (.darkAqua, [RGB(r: 185, g: 136, b: 105), RGB(r: 176, g: 121, b: 83), RGB(r: 128, g: 127, b: 142), RGB(r: 143, g: 110, b: 100)]),
            (.aqua, [RGB(r: 135, g: 135, b: 137), RGB(r: 157, g: 155, b: 161), RGB(r: 251, g: 207, b: 179)])
        ]
        for (name, capturedGlass) in capturedGlassByAppearance {
            let appearance = NSAppearance(named: name)!
            let tokens = [NordTheme.secondaryText, NordTheme.mutedText].map { resolve($0, appearance).rgb }
            for glass in capturedGlass {
                let surface = over(NordTheme.backdropScrim, glass, appearance)
                let chip = over(NordTheme.pillContainerFill, surface, appearance)
                for text in tokens {
                    #expect(contrast(text, surface) >= 4.5, "\(name.rawValue) text on glass \(glass)")
                    #expect(contrast(text, chip) >= 4.5, "\(name.rawValue) text on chip over glass \(glass)")
                }
            }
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
