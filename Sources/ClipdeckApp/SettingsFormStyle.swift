import AppKit

/// Shared visual tokens and form layout for the Settings window.
/// Colours are dynamic so dark and light appearances both resolve correctly.
enum SettingsStyle {
    static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let windowBackground = NordTheme.solidFallbackWindow
    static let sectionSurface = NordTheme.cardIdle
    static let sectionBorder = NordTheme.cardBorderIdle
    static let fieldSurface = NordTheme.codeWellFill
    static let fieldBorder = NordTheme.pillContainerBorder
    static let primaryText = NordTheme.primaryText
    /// Secondary grey chosen for at least 4.5:1 against both surfaces in each appearance.
    static let secondaryText = NordTheme.secondaryText
    static let success = NordTheme.sage
    static let warning = NordTheme.terracotta
    static let accent = NordTheme.appleBlue

    // Type scale: three sizes.
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: 13)
    static let helperFont = NSFont.systemFont(ofSize: 11)
    static let monoFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    // 8pt grid.
    static let labelWidth: CGFloat = 152
    static let columnGap: CGFloat = 16
    static let controlWidth: CGFloat = 280
    static let helperMaxWidth: CGFloat = 420
    static let rowHeight: CGFloat = 38
    static let sectionRadius: CGFloat = 14
    static let sectionPadding: CGFloat = 12
    static let innerRadius: CGFloat = sectionRadius - 8
    static let windowInset: CGFloat = 16
}

/// A grouped section: header plus rows on a layered surface.
final class SettingsSectionView: NSView {
    let rows = NSStackView()
    let sectionTitle: String

    init(title: String, showTitleHeader: Bool = false) {
        self.sectionTitle = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        let header = NSTextField(labelWithString: title)
        header.font = SettingsStyle.titleFont
        header.textColor = SettingsStyle.primaryText
        header.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        let pad = SettingsStyle.sectionPadding
        addSubview(rows)
        if showTitleHeader {
            addSubview(header)
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: topAnchor, constant: pad),
                header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                header.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -pad),
                rows.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            ])
        } else {
            rows.topAnchor.constraint(equalTo: topAnchor, constant: pad).isActive = true
        }
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad + 4),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    private let specularLine = CALayer()

    override func layout() {
        super.layout()
        if specularLine.superlayer == nil {
            layer?.addSublayer(specularLine)
        }
        specularLine.frame = CGRect(x: 12, y: bounds.height - 1, width: max(0, bounds.width - 24), height: 1)
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = SettingsStyle.sectionRadius
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = SettingsStyle.sectionSurface.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = SettingsStyle.sectionBorder.cgColor
            layer?.shadowColor = NordTheme.shadowTint.cgColor
            layer?.shadowOpacity = 1
            layer?.shadowRadius = 8
            layer?.shadowOffset = CGSize(width: 0, height: -2)
            specularLine.backgroundColor = NordTheme.specularTop.cgColor
        }
    }

    func add(_ view: NSView) {
        let isFootnote = view is SettingsFootnoteRowView
        if !rows.arrangedSubviews.isEmpty && !isFootnote {
            let sep = AdaptiveFillView(fill: NordTheme.hairline)
            sep.translatesAutoresizingMaskIntoConstraints = false
            rows.addArrangedSubview(sep)
            NSLayoutConstraint.activate([
                sep.widthAnchor.constraint(equalTo: rows.widthAnchor),
                sep.heightAnchor.constraint(equalToConstant: 1),
            ])
        }
        rows.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }
}

/// Marker subclass so SettingsSectionView omits a separator line above footnote helper rows.
final class SettingsFootnoteRowView: NSView {}

enum SettingsForm {
    static func label(_ text: String) -> NSTextField {
        let clean = text.hasSuffix(":") ? String(text.dropLast()) : text
        let l = NSTextField(labelWithString: clean)
        l.alignment = .left
        l.font = SettingsStyle.bodyFont
        l.textColor = SettingsStyle.primaryText
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    /// Native macOS 27 grouped settings row: title left-aligned, control(s) right-aligned.
    static func row(_ label: String?, _ controls: [NSView], height: CGFloat = SettingsStyle.rowHeight) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        var resolvedTitle = label
        if resolvedTitle == nil, controls.count == 1, let cb = controls[0] as? NSButton, !cb.title.isEmpty {
            resolvedTitle = cb.title
            cb.title = ""
        } else if resolvedTitle != nil, controls.count == 1, let cb = controls[0] as? NSButton, !cb.title.isEmpty {
            resolvedTitle = cb.title
            cb.title = ""
        }

        let group = NSStackView(views: controls)
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = 8
        group.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(group)

        if let title = resolvedTitle, !title.isEmpty {
            let l = self.label(title)
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addSubview(l)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
                l.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
                l.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                l.trailingAnchor.constraint(lessThanOrEqualTo: group.leadingAnchor, constant: -12),
                group.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
                group.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                group.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 4),
                group.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -4),
            ])
        } else {
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
                group.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 4),
                group.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
                group.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                group.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 4),
                group.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -4),
            ])
        }
        return row
    }

    /// Footnote helper text below a row, left-aligned, secondary grey.
    static func helper(_ text: String) -> (row: NSView, label: NSTextField) {
        let h = NSTextField(wrappingLabelWithString: text)
        h.font = SettingsStyle.helperFont
        h.textColor = SettingsStyle.secondaryText
        h.maximumNumberOfLines = 0
        return (helperView(h), h)
    }

    static func helperView(_ view: NSView) -> NSView {
        let row = SettingsFootnoteRowView()
        row.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 0),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8),
        ])
        return row
    }

    /// Full-width block inside a grouped card (privacy bundle list, MCP snippet, client list).
    static func controlBlock(_ view: NSView) -> NSView {
        let row = SettingsFootnoteRowView()
        row.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8),
        ])
        return row
    }

    static func fixedWidth(_ view: NSView, _ width: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
}

/// Bordered, rounded text container used for the privacy list and the MCP snippet.
final class SettingsTextBox: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = SettingsStyle.innerRadius
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = SettingsStyle.fieldSurface.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = SettingsStyle.fieldBorder.cgColor
        }
    }
}

/// 6pt capsule knob for Settings scroll views.
final class SettingsScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 12 }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 0 else { return }
        let r = NSRect(x: knob.midX - 3, y: knob.minY + 2, width: 6, height: max(0, knob.height - 4))
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.32).setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
    }
}

/// Push button on public Liquid Glass (NSGlassEffectView, interactive on macOS 27).
/// Falls back to a solid capsule when Reduce Transparency is on or glass is unavailable.
final class SettingsGlassButton: NSView {
    let button: NSButton
    private let glass: NSView?
    private let solid = NSView()

    init(title: String, target: AnyObject?, action: Selector) {
        button = NSButton(title: title, target: target, action: action)
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.style = .regular
            if #available(macOS 27.0, *) { g.effectIsInteractive = true }
            glass = g
        } else {
            glass = nil
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.font = SettingsStyle.bodyFont
        button.contentTintColor = SettingsStyle.primaryText
        button.translatesAutoresizingMaskIntoConstraints = false
        let size = button.intrinsicContentSize
        let width = ceil(size.width) + 28
        let height: CGFloat = 28

        solid.wantsLayer = true
        solid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(solid)
        if let glass {
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView {
                g.cornerRadius = height / 2
                let holder = NSView()
                g.contentView = holder
            }
        }
        addSubview(button)
        NSLayoutConstraint.activate([
            solid.leadingAnchor.constraint(equalTo: leadingAnchor),
            solid.trailingAnchor.constraint(equalTo: trailingAnchor),
            solid.topAnchor.constraint(equalTo: topAnchor),
            solid.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: height),
        ])
        updateSurface()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }

    private func updateSurface() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useGlass = glass != nil && !reduce
        glass?.isHidden = !useGlass
        solid.isHidden = useGlass
        solid.layer?.cornerRadius = bounds.height > 0 ? bounds.height / 2 : 14
        solid.layer?.cornerCurve = .continuous
        solid.layer?.backgroundColor = SettingsStyle.fieldSurface.cgColor
        solid.layer?.borderWidth = 1
        solid.layer?.borderColor = SettingsStyle.fieldBorder.cgColor
    }

    override func layout() {
        super.layout()
        solid.layer?.cornerRadius = bounds.height / 2
    }
}


/// Native macOS 27 Liquid Glass sidebar tab row matching Ledge Settings.
final class SettingsSidebarRowView: NSView {
    let sectionID: String
    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeColor: NSColor
    private let onSelect: (String) -> Void
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    var isSelected: Bool = false {
        didSet { updateAppearance() }
    }

    init(id: String, title: String, symbolName: String, badgeColor: NSColor, onSelect: @escaping (String) -> Void) {
        self.sectionID = id
        self.badgeColor = badgeColor
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 6
        iconBadge.layer?.cornerCurve = .continuous
        iconBadge.layer?.backgroundColor = badgeColor.cgColor

        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?.withSymbolConfiguration(cfg)
        iconView.contentTintColor = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = NordTheme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconBadge)
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            iconBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 22),
            iconBadge.heightAnchor.constraint(equalToConstant: 22),
            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect(sectionID)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            iconBadge.layer?.backgroundColor = badgeColor.cgColor
            if isSelected {
                layer?.backgroundColor = NordTheme.appleBlue.withAlphaComponent(0.18).cgColor
                titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
                titleLabel.textColor = NordTheme.appleBlue
            } else if isHovered {
                layer?.backgroundColor = NordTheme.pillHoverFill.cgColor
                titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
                titleLabel.textColor = NordTheme.primaryText
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
                titleLabel.textColor = NordTheme.primaryText
            }
        }
    }
}
