import AppKit

/// Shared card action button: one rounded shape, 28pt tall hit area.
/// States: rest, hover, pressed, focus, disabled. Primary buttons carry the accent fill and a label.
final class CardActionButton: FirstClickView {
    var onClick: (() -> Void)?
    var isEnabled: Bool = true { didSet { updateStyle() } }
    private let primary: Bool
    private let originalSymbol: String
    private let originalTitle: String?
    private let iconView = NSImageView()
    private var titleLabel: NSTextField?
    private var isHovered = false
    private var isPressed = false
    private var isShowingCopied = false
    private var feedbackGeneration = 0
    private var tracking: NSTrackingArea?

    init(title: String?, symbolName: String, primary: Bool, tooltip: String) {
        self.primary = primary
        self.originalSymbol = symbolName
        self.originalTitle = title
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        toolTip = tooltip
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(title ?? tooltip)

        iconView.image = Self.symbolImage(symbolName, description: tooltip)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        var constraints: [NSLayoutConstraint] = [
            heightAnchor.constraint(equalToConstant: 28),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14)
        ]
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = NordTheme.sansFont(size: 11.5, weight: .semibold)
            label.textColor = primary ? .white : NordTheme.primaryText
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            titleLabel = label
            constraints += [
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                label.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        } else {
            constraints += [
                widthAnchor.constraint(equalToConstant: 28),
                iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
            ]
        }
        NSLayoutConstraint.activate(constraints)
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private static func symbolImage(_ name: String, description: String?) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
    }

    func showCopied() {
        feedbackGeneration += 1
        let generation = feedbackGeneration
        isShowingCopied = true
        iconView.image = Self.symbolImage("checkmark", description: "Copied")
        titleLabel?.stringValue = "Copied"
        updateStyle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.feedbackGeneration == generation else { return }
            self.isShowingCopied = false
            self.iconView.image = Self.symbolImage(self.originalSymbol, description: self.toolTip)
            if let originalTitle = self.originalTitle { self.titleLabel?.stringValue = originalTitle }
            self.updateStyle()
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func becomeFirstResponder() -> Bool {
        guard isEnabled else { return false }
        layer?.borderWidth = 2
        layer?.borderColor = NordTheme.frostCyan.cgColor
        return true
    }
    override func resignFirstResponder() -> Bool { layer?.borderWidth = 0; return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateStyle()
    }
    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateStyle()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateStyle()
    }
    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateStyle()
        if inside { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isShowingCopied {
                layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(isPressed ? 0.78 : 0.95).cgColor
            } else if primary {
                let alpha: CGFloat = !isEnabled ? 0.30 : (isPressed ? 0.78 : (isHovered ? 1.0 : 0.92))
                layer?.backgroundColor = NordTheme.appleBlueButton.withAlphaComponent(alpha).cgColor
            } else {
                layer?.backgroundColor = (isPressed ? NordTheme.pillActiveFill : (isHovered ? NordTheme.pillHoverFill : NordTheme.badgeFill)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = NordTheme.hairline.cgColor
            }
            let fgAlpha: CGFloat = isEnabled ? 1.0 : 0.40
            let fgColor: NSColor = (primary || isShowingCopied) ? .white : NordTheme.primaryText
            iconView.contentTintColor = fgColor.withAlphaComponent(fgAlpha)
            titleLabel?.textColor = fgColor.withAlphaComponent(fgAlpha)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                layer?.setAffineTransform(isPressed ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity)
            } else {
                layer?.setAffineTransform(.identity)
            }
        }
    }
}
