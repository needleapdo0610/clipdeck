import AppKit
import ClipdeckCore
import QuartzCore
import ImageIO

public enum NordTheme {
    public static func color(hex: String, alpha: CGFloat = 1.0) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return NSColor.white.withAlphaComponent(alpha)
        }
        return NSColor(
            calibratedRed: CGFloat((val >> 16) & 0xFF) / 255.0,
            green: CGFloat((val >> 8) & 0xFF) / 255.0,
            blue: CGFloat(val & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    public static let smokedTint = NSColor(calibratedRed: 0.048, green: 0.062, blue: 0.088, alpha: 0.72)
    public static let backdropScrim = NSColor(calibratedRed: 0.035, green: 0.046, blue: 0.068, alpha: 0.52)

    public static let primaryText = color(hex: "#ECEFF4", alpha: 0.94)
    public static let secondaryText = NSColor.white.withAlphaComponent(0.56)
    public static let mutedText = NSColor.white.withAlphaComponent(0.38)

    public static let outerBorder = NSColor.white.withAlphaComponent(0.16)
    public static let hairline = NSColor.white.withAlphaComponent(0.08)

    public static let cardIdle = NSColor.white.withAlphaComponent(0.055)
    public static let cardHover = NSColor.white.withAlphaComponent(0.095)
    public static let cardSelected = NSColor.white.withAlphaComponent(0.125)
    public static let cardBorderIdle = NSColor.white.withAlphaComponent(0.10)
    public static let cardBorderHover = NSColor.white.withAlphaComponent(0.20)
    public static let cardBorderSelected = color(hex: "#88C0D0", alpha: 0.75)

    public static let pillContainerFill = NSColor.white.withAlphaComponent(0.06)
    public static let pillContainerBorder = NSColor.white.withAlphaComponent(0.11)
    public static let pillActiveFill = NSColor.white.withAlphaComponent(0.16)
    public static let pillActiveBorder = NSColor.white.withAlphaComponent(0.24)

    public static let frostCyan = color(hex: "#88C0D0")
    public static let frostBlue = color(hex: "#81A1C1")
    public static let terracotta = color(hex: "#D08770")
    public static let sage = color(hex: "#A3BE8C")
    public static let amber = color(hex: "#EBCB8B")
    public static let lavender = color(hex: "#B48EAD")

    public static func accent(for kind: ClipKind) -> NSColor {
        color(hex: kind.accentHex)
    }

    public static func monoFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    public static func sansFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    public static func trackedMicroLabel(_ text: String, color: NSColor = secondaryText, size: CGFloat = 9.5) -> NSAttributedString {
        NSAttributedString(string: text.uppercased(), attributes: [
            .font: monoFont(size: size, weight: .semibold),
            .foregroundColor: color,
            .kern: 0.75
        ])
    }

    public static func highlightCode(_ source: String, fontSize: CGFloat = 10.5) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let font = monoFont(size: fontSize, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2.0
        para.lineBreakMode = .byTruncatingTail

        for token in CodeHighlighter.tokenize(source) {
            let fg: NSColor
            switch token.kind {
            case .plain: fg = primaryText.withAlphaComponent(0.88)
            case .keyword: fg = frostBlue
            case .string: fg = sage
            case .comment: fg = NSColor.white.withAlphaComponent(0.38)
            case .number: fg = lavender
            case .type: fg = amber
            }
            result.append(NSAttributedString(string: token.text, attributes: [
                .font: font,
                .foregroundColor: fg,
                .paragraphStyle: para
            ]))
        }
        return result
    }
}

/// Smoked Liquid Glass surface (NSGlassEffectView on macOS 26+, dark HUD NSVisualEffectView fallback).
public final class GlassSurfaceView: NSView {
    public let contentContainer = FirstClickView()
    private let cornerRadiusValue: CGFloat

    public init(cornerRadius: CGFloat = 20, tint: NSColor = NordTheme.smokedTint, scrim: NSColor = NordTheme.backdropScrim) {
        self.cornerRadiusValue = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.borderColor = NordTheme.outerBorder.cgColor

        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = scrim.cgColor

        if #available(macOS 26.0, *) {
            contentContainer.translatesAutoresizingMaskIntoConstraints = true
            contentContainer.autoresizingMask = [.width, .height]
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            glass.contentView = contentContainer
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            let vfx = NSVisualEffectView()
            vfx.material = .hudWindow
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = cornerRadius
            vfx.layer?.cornerCurve = .continuous
            vfx.translatesAutoresizingMaskIntoConstraints = false
            addSubview(vfx)
            vfx.addSubview(contentContainer)
            NSLayoutConstraint.activate([
                vfx.leadingAnchor.constraint(equalTo: leadingAnchor),
                vfx.trailingAnchor.constraint(equalTo: trailingAnchor),
                vfx.topAnchor.constraint(equalTo: topAnchor),
                vfx.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: vfx.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: vfx.trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: vfx.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: vfx.bottomAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

public class FirstClickView: NSView {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

public class FirstClickButton: NSButton {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

public final class HorizontalWheelScrollView: NSScrollView {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 18.0
        guard abs(delta) > 0.01, let doc = documentView else {
            super.scrollWheel(with: event)
            return
        }
        var origin = contentView.bounds.origin
        let maxX = max(0, doc.bounds.width - contentView.bounds.width)
        origin.x = min(max(origin.x - delta, 0), maxX)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

public final class CapsulePillButton: FirstClickView {
    /// Pinboard represented by this pill (nil for ALL / filter chips / +).
    public var dropPinboardID: String?
    public var acceptsClipDrops = false {
        didSet { if acceptsClipDrops { registerForDraggedTypes(DropReader.acceptedTypes) } }
    }
    weak var dropDelegate: DrawerDropDelegate?
    private var isDropTargeted = false

    private let label = NSTextField(labelWithString: "")
    private var dotView: NSView?
    private var isHovered = false
    private var tracking: NSTrackingArea?

    public var isSelected: Bool = false {
        didSet { updateStyle() }
    }
    /// When true the selected fill is drawn by a shared sliding indicator behind the chips.
    public var selectionDrawnExternally = false {
        didSet { updateStyle() }
    }
    public var onClick: (() -> Void)?
    public var onRightClick: ((NSEvent) -> Void)?

    public init(title: String, accentHex: String? = nil, mono: Bool = false, fontSize: CGFloat = 11.0) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = mono ? NordTheme.monoFont(size: fontSize, weight: .medium) : NordTheme.sansFont(size: fontSize, weight: .medium)
        label.textColor = NordTheme.primaryText
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let hex = accentHex {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NordTheme.color(hex: hex).cgColor
            dot.layer?.cornerRadius = 3
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6),
                dot.heightAnchor.constraint(equalToConstant: 6)
            ])
            dotView = dot
            stack.addArrangedSubview(dot)
        }
        stack.addArrangedSubview(label)
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateStyle()
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateStyle()
    }

    public override func mouseDown(with event: NSEvent) {
        layer?.setAffineTransform(CGAffineTransform(scaleX: 0.96, y: 0.96))
    }

    public override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        layer?.setAffineTransform(.identity)
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsClipDrops, !DropReader.read(sender.draggingPasteboard).isEmpty else { return [] }
        isDropTargeted = true
        updateStyle()
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargeted = false
        updateStyle()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTargeted = false
        updateStyle()
        guard acceptsClipDrops, let dropPinboardID else { return false }
        let c = DropReader.read(sender.draggingPasteboard)
        guard !c.isEmpty else { return false }
        return dropDelegate?.drawerPerformDrop(c, pinboardID: dropPinboardID) ?? false
    }

    private func updateStyle() {
        if isDropTargeted {
            layer?.backgroundColor = NordTheme.frostCyan.withAlphaComponent(0.28).cgColor
            layer?.borderColor = NordTheme.frostCyan.withAlphaComponent(0.9).cgColor
            label.textColor = NordTheme.primaryText
        } else if isSelected && selectionDrawnExternally {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            label.textColor = NordTheme.primaryText
        } else if isSelected {
            layer?.backgroundColor = NordTheme.pillActiveFill.cgColor
            layer?.borderColor = NordTheme.pillActiveBorder.cgColor
            label.textColor = NordTheme.primaryText
        } else if isHovered {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
            label.textColor = NordTheme.primaryText.withAlphaComponent(0.90)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            label.textColor = NordTheme.secondaryText
        }
    }
}

public final class CircularGlassButton: FirstClickView {
    private let iconView = NSImageView()
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private var feedbackGeneration = 0
    private var originalImage: NSImage?
    private var isShowingCopied = false
    public var onClick: (() -> Void)?

    public func showCopied() {
        feedbackGeneration += 1
        isShowingCopied = true
        let generation = feedbackGeneration
        iconView.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        iconView.contentTintColor = .systemGreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.feedbackGeneration == generation else { return }
            self.iconView.image = self.originalImage
            self.isShowingCopied = false
            self.updateStyle()
        }
    }

    public init(symbolName: String, size: CGFloat = 28, iconPointSize: CGFloat = 12, tooltip: String? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.borderWidth = 1.0
        toolTip = tooltip
        translatesAutoresizingMaskIntoConstraints = false

        let cfg = NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?.withSymbolConfiguration(cfg)
        originalImage = iconView.image
        iconView.contentTintColor = NordTheme.secondaryText
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateStyle()
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateStyle()
    }

    public override func mouseDown(with event: NSEvent) {
        layer?.setAffineTransform(CGAffineTransform(scaleX: 0.94, y: 0.94))
    }

    public override func mouseUp(with event: NSEvent) {
        layer?.setAffineTransform(.identity)
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }

    private func updateStyle() {
        if isHovered {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            iconView.contentTintColor = NordTheme.primaryText
        } else {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
            iconView.contentTintColor = NordTheme.secondaryText
        }
        if isShowingCopied { iconView.contentTintColor = .systemGreen }
    }
}

public final class MediaCache: @unchecked Sendable {
    public static let shared = MediaCache()
    private let thumbCache = NSCache<NSString, NSImage>()
    private let iconCache = NSCache<NSString, NSImage>()
    private let ioQueue = DispatchQueue(label: "io.clipdeck.media.cache", qos: .userInitiated)

    private init() {
        thumbCache.countLimit = 120
        iconCache.countLimit = 64
    }

    public func cachedThumbnail(path: String) -> NSImage? {
        thumbCache.object(forKey: path as NSString)
    }

    public func loadThumbnail(path: String, completion: @escaping (NSImage?) -> Void) {
        if let hit = thumbCache.object(forKey: path as NSString) {
            completion(hit)
            return
        }
        ioQueue.async { [weak self] in
            let isGIF = (path as NSString).pathExtension.lowercased() == "gif"
            let decoded: NSImage?
            if isGIF {
                decoded = NSImage(contentsOfFile: path)
            } else if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                } else {
                    decoded = NSImage(contentsOfFile: path)
                }
            } else {
                decoded = NSImage(contentsOfFile: path)
            }
            guard let img = decoded else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self?.thumbCache.setObject(img, forKey: path as NSString)
            DispatchQueue.main.async { completion(img) }
        }
    }

    public func storeThumbnail(_ image: NSImage, forPath path: String) {
        thumbCache.setObject(image, forKey: path as NSString)
    }

    public func appIcon(bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let hit = iconCache.object(forKey: bundleID as NSString) {
            return hit
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        iconCache.setObject(icon, forKey: bundleID as NSString)
        return icon
    }
}
