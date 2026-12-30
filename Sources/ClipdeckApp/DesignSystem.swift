import AppKit
import ClipdeckCore
import QuartzCore
import ImageIO

public enum NordTheme {
    private static func hexColor(_ hex: UInt, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    public static func isDark(_ appearance: NSAppearance? = nil) -> Bool {
        let app = appearance ?? NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        return app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    public static func adaptive(dark: @escaping @Sendable () -> NSColor, light: @escaping @Sendable () -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark() : light()
        }
    }

    public static func adaptiveHex(dark: UInt, darkAlpha: CGFloat = 1.0, light: UInt, lightAlpha: CGFloat = 1.0) -> NSColor {
        adaptive(dark: { hexColor(dark, alpha: darkAlpha) }, light: { hexColor(light, alpha: lightAlpha) })
    }

    public static func color(hex: String, alpha: CGFloat = 1.0) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return NSColor.labelColor.withAlphaComponent(alpha)
        }
        return NSColor(
            srgbRed: CGFloat((val >> 16) & 0xFF) / 255.0,
            green: CGFloat((val >> 8) & 0xFF) / 255.0,
            blue: CGFloat(val & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    // MARK: - Apple macOS 27 Adaptive Liquid Glass & Elevated Surface Tokens (matching Ledge DiaPalette)

    // Glass alone follows the backdrop: dark glass over a bright wallpaper reaches the luminance of grey text.
    // The scrim bounds the surface so secondary and muted text keep 4.5:1 over bright and dark wallpapers.
    public static let backdropScrim = adaptiveHex(dark: 0x121216, darkAlpha: 0.60, light: 0xF5F5F8, lightAlpha: 0.55)
    public static let solidFallbackWindow = adaptiveHex(dark: 0x1A1A1C, light: 0xFAFAFC)

    public static let primaryText = adaptiveHex(dark: 0xF5F5F7, light: 0x1D1D1F)
    public static let secondaryText = adaptiveHex(dark: 0xE5E5EA, light: 0x38383A)
    public static let mutedText = adaptiveHex(dark: 0xCDCDD2, light: 0x444449)

    public static let outerBorder = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.14, light: 0x000000, lightAlpha: 0.10)
    public static let hairline = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0x000000, lightAlpha: 0.07)
    public static let specularTop = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.15, light: 0xFFFFFF, lightAlpha: 0.88)

    public static let cardIdle = adaptiveHex(dark: 0x232326, light: 0xFFFFFF)
    public static let cardHover = adaptiveHex(dark: 0x2C2C30, light: 0xF5F5F8)
    public static let cardSelected = adaptiveHex(dark: 0x262E3C, light: 0xEEF5FF)
    public static let cardBorderIdle = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.10, light: 0x000000, lightAlpha: 0.08)
    public static let cardBorderHover = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.20, light: 0x000000, lightAlpha: 0.15)
    public static let cardBorderSelected = adaptiveHex(dark: 0x0A84FF, darkAlpha: 0.92, light: 0x007AFF, lightAlpha: 0.88)
    public static let codeWellFill = adaptiveHex(dark: 0x18181B, light: 0xF2F2F6)
    public static let badgeFill = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0x000000, lightAlpha: 0.055)

    public static let shadowTint = adaptive(
        dark: { NSColor(srgbRed: 0.04, green: 0.06, blue: 0.14, alpha: 0.50) },
        light: { NSColor(srgbRed: 0.14, green: 0.20, blue: 0.34, alpha: 0.14) }
    )

    public static let pillContainerFill = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.07, light: 0x000000, lightAlpha: 0.045)
    public static let pillContainerBorder = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.12, light: 0x000000, lightAlpha: 0.08)
    public static let pillActiveFill = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.16, light: 0xFFFFFF, lightAlpha: 0.92)
    public static let pillActiveBorder = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.24, light: 0x000000, lightAlpha: 0.12)
    public static let pillHoverFill = adaptiveHex(dark: 0xFFFFFF, darkAlpha: 0.10, light: 0x000000, lightAlpha: 0.065)

    // Apple Semantic Accents (4.5:1 button contrast on appleBlueButton)
    public static let appleBlue = adaptiveHex(dark: 0x0A84FF, light: 0x007AFF)
    public static let appleBlueButton = adaptiveHex(dark: 0x0A6CE0, light: 0x0064D2)
    public static let frostCyan = appleBlue
    public static let frostBlue = adaptiveHex(dark: 0x64D2FF, light: 0x007AFF)
    public static let terracotta = adaptiveHex(dark: 0xFF9F0A, light: 0xD97706)
    public static let sage = adaptiveHex(dark: 0x30D158, light: 0x1E8E3E)
    public static let amber = adaptiveHex(dark: 0xFFD60A, light: 0xB45309)
    public static let lavender = adaptiveHex(dark: 0xBF5AF2, light: 0x9333EA)

    public static func accent(for kind: ClipKind) -> NSColor {
        switch kind {
        case .text: return adaptiveHex(dark: 0x98989F, light: 0x66666B)
        case .code: return adaptiveHex(dark: 0xFF9F0A, light: 0xD97706)
        case .link: return appleBlue
        case .image: return lavender
        case .color: return adaptiveHex(dark: 0xFF375F, light: 0xE11D48)
        case .file: return sage
        }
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
            .kern: 0.70
        ])
    }

    public static func highlightCode(_ source: String, fontSize: CGFloat = 10.5) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let font = monoFont(size: fontSize, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2.0
        para.lineBreakMode = .byTruncatingTail
        // Comments sit on the opaque code well, so they can stay dimmer than mutedText and still pass 4.5:1.
        let commentColor = adaptiveHex(dark: 0x98989F, light: 0x66666B)

        for token in CodeHighlighter.tokenize(source) {
            let fg: NSColor
            switch token.kind {
            case .plain: fg = primaryText.withAlphaComponent(0.90)
            case .keyword: fg = appleBlue
            case .string: fg = sage
            case .comment: fg = commentColor
            case .number: fg = lavender
            case .type: fg = terracotta
            }
            result.append(NSAttributedString(string: token.text, attributes: [
                .font: font,
                .foregroundColor: fg,
                .paragraphStyle: para
            ]))
        }
        return result
    }

    /// Spring helper matching Apple Liquid Glass motion (hover k260 c21, press/reflow k420 c31).
    public static func spring(keyPath: String, stiffness: CGFloat = 260, damping: CGFloat = 21) -> CASpringAnimation {
        let anim = CASpringAnimation(keyPath: keyPath)
        anim.mass = 1.0
        anim.stiffness = stiffness
        anim.damping = damping
        anim.duration = anim.settlingDuration
        return anim
    }
}

/// Native macOS 26/27 Liquid Glass container (NSGlassEffectView) with Reduce Transparency solid fallback and Light/Dark adaptation.

/// NSView whose layer fill and optional border resolve dynamically on Light/Dark appearance changes.
public final class AdaptiveFillView: NSView {
    public var fillColor: NSColor { didSet { needsDisplay = true } }
    public var borderColor: NSColor? { didSet { needsDisplay = true } }
    public var borderWidthValue: CGFloat = 0 { didSet { needsDisplay = true } }
    public var cornerRadiusValue: CGFloat = 0 { didSet { needsDisplay = true } }

    public init(fill: NSColor, border: NSColor? = nil, borderWidth: CGFloat = 0, cornerRadius: CGFloat = 0) {
        self.fillColor = fill
        self.borderColor = border
        self.borderWidthValue = borderWidth
        self.cornerRadiusValue = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    public override var wantsUpdateLayer: Bool { true }
    public override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            layer?.cornerRadius = cornerRadiusValue
            layer?.cornerCurve = .continuous
            layer?.borderWidth = borderWidthValue
            layer?.borderColor = borderColor?.cgColor
        }
    }
}

public final class GlassSurfaceView: NSView {
    public let contentContainer = NSView()
    private let cornerRadius: CGFloat
    private let scrim: NSColor
    private var fallbackVisualEffect: NSVisualEffectView?
    private let solidFallback = NSView()
    private let specularTopLine = CALayer()
    private var reduceTransparencyObserver: NSObjectProtocol?

    public init(cornerRadius: CGFloat = 20, scrim: NSColor = NordTheme.backdropScrim) {
        self.cornerRadius = cornerRadius
        self.scrim = scrim
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0

        solidFallback.wantsLayer = true
        solidFallback.layer?.cornerRadius = cornerRadius
        solidFallback.layer?.cornerCurve = .continuous
        solidFallback.translatesAutoresizingMaskIntoConstraints = false
        addSubview(solidFallback)
        NSLayoutConstraint.activate([
            solidFallback.leadingAnchor.constraint(equalTo: leadingAnchor),
            solidFallback.trailingAnchor.constraint(equalTo: trailingAnchor),
            solidFallback.topAnchor.constraint(equalTo: topAnchor),
            solidFallback.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        contentContainer.wantsLayer = true

        if #available(macOS 26.0, *) {
            // Constraints, not an autoresizing mask: the mask let the content lag one layout
            // pass behind the glass (1280 wide inside a 1520 drawer) after the panel resized.
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            glass.contentView = contentContainer
            NSLayoutConstraint.activate([
                contentContainer.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: glass.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: glass.bottomAnchor)
            ])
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
            fallbackVisualEffect = vfx
        }

        layer?.addSublayer(specularTopLine)
        reduceTransparencyObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAppearance()
        }
        refreshAppearance()
    }

    deinit {
        if let reduceTransparencyObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(reduceTransparencyObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        specularTopLine.frame = CGRect(x: cornerRadius * 0.7, y: bounds.height - 1.0, width: max(0, bounds.width - cornerRadius * 1.4), height: 0.75)
        CATransaction.commit()
    }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            layer?.borderColor = NordTheme.outerBorder.cgColor
            specularTopLine.backgroundColor = NordTheme.specularTop.cgColor
            solidFallback.layer?.backgroundColor = NordTheme.solidFallbackWindow.cgColor
            solidFallback.isHidden = !solid
            // Never hide the glass: contentContainer is its contentView, so the opaque fill covers the glass instead.
            contentContainer.layer?.backgroundColor = (solid ? NordTheme.solidFallbackWindow : scrim).cgColor
        }
    }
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

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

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
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.setAffineTransform(CGAffineTransform(scaleX: 0.97, y: 0.97))
        }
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isDropTargeted {
                layer?.backgroundColor = NordTheme.appleBlue.withAlphaComponent(0.24).cgColor
                layer?.borderColor = NordTheme.appleBlue.withAlphaComponent(0.90).cgColor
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
                layer?.backgroundColor = NordTheme.pillHoverFill.cgColor
                layer?.borderColor = NordTheme.pillContainerBorder.cgColor
                label.textColor = NordTheme.primaryText
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderColor = NSColor.clear.cgColor
                label.textColor = NordTheme.secondaryText
            }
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
    private var iconPointSize: CGFloat = 12
    public var onClick: (() -> Void)?

    public func showCopied() {
        feedbackGeneration += 1
        isShowingCopied = true
        let generation = feedbackGeneration
        iconView.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium))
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
        self.iconPointSize = iconPointSize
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

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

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
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.setAffineTransform(CGAffineTransform(scaleX: 0.94, y: 0.94))
        }
    }

    public override func mouseUp(with event: NSEvent) {
        layer?.setAffineTransform(.identity)
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHovered ? NordTheme.pillActiveFill : NordTheme.pillContainerFill).cgColor
            layer?.borderColor = (isHovered ? NordTheme.pillActiveBorder : NordTheme.pillContainerBorder).cgColor
            if !isShowingCopied {
                iconView.contentTintColor = isHovered ? NordTheme.primaryText : NordTheme.secondaryText
            }
        }
    }
}

/// Decodes and plays animated GIFs via CGImageSource so GIF cards animate smoothly on-screen.
public final class AnimatedGIFView: NSView {
    private var frames: [CGImage] = []
    private var delays: [TimeInterval] = []
    private var frameIndex = 0
    private var timer: Timer?
    private var isPlaying = false
    private let imageLayer = CALayer()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        layer?.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    public func loadGIF(at url: URL) {
        stop()
        frames.removeAll()
        delays.removeAll()
        frameIndex = 0
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        let count = min(CGImageSourceGetCount(source), 90)
        for i in 0..<count {
            guard let img = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            frames.append(img)
            var delay: TimeInterval = 0.08
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? TimeInterval, unclamped > 0.01 {
                    delay = unclamped
                } else if let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? TimeInterval, clamped > 0.01 {
                    delay = clamped
                }
            }
            delays.append(max(0.03, delay))
        }
        if let first = frames.first {
            imageLayer.contents = first
        }
    }

    public func start() {
        guard frames.count > 1, !isPlaying, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        isPlaying = true
        scheduleNext()
    }

    public func stop() {
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    private func scheduleNext() {
        guard isPlaying, !frames.isEmpty else { return }
        let delay = delays[frameIndex % delays.count]
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.isPlaying, !self.frames.isEmpty else { return }
            self.frameIndex = (self.frameIndex + 1) % self.frames.count
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.imageLayer.contents = self.frames[self.frameIndex]
            CATransaction.commit()
            self.scheduleNext()
        }
    }

    deinit { stop() }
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
