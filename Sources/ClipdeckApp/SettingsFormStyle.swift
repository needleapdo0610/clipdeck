import AppKit

/// Shared visual tokens and form layout for the Settings window.
/// Colours are dynamic so dark and light appearances both resolve correctly.
enum SettingsStyle {
    static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let windowBackground = dynamic(
        dark: NSColor(calibratedRed: 0.063, green: 0.078, blue: 0.106, alpha: 1),
        light: NSColor(calibratedRed: 0.925, green: 0.933, blue: 0.945, alpha: 1))
    static let sectionSurface = dynamic(
        dark: NSColor(calibratedWhite: 1, alpha: 0.05),
        light: NSColor(calibratedWhite: 1, alpha: 1))
    static let sectionBorder = dynamic(
        dark: NSColor(calibratedWhite: 1, alpha: 0.08),
        light: NSColor(calibratedWhite: 0, alpha: 0.08))
    static let fieldSurface = dynamic(
        dark: NSColor(calibratedWhite: 0, alpha: 0.22),
        light: NSColor(calibratedRed: 0.953, green: 0.957, blue: 0.965, alpha: 1))
    static let fieldBorder = dynamic(
        dark: NSColor(calibratedWhite: 1, alpha: 0.12),
        light: NSColor(calibratedWhite: 0, alpha: 0.12))
    static let primaryText = dynamic(
        dark: NSColor(calibratedWhite: 0.95, alpha: 1),
        light: NSColor(calibratedWhite: 0.10, alpha: 1))
    /// Secondary grey chosen for at least 4.5:1 against both surfaces in each appearance.
    static let secondaryText = dynamic(
        dark: NSColor(calibratedWhite: 1, alpha: 0.66),
        light: NSColor(calibratedWhite: 0, alpha: 0.62))
    static let success = dynamic(
        dark: NSColor(calibratedRed: 0.64, green: 0.75, blue: 0.55, alpha: 1),
        light: NSColor(calibratedRed: 0.20, green: 0.42, blue: 0.13, alpha: 1))
    static let warning = dynamic(
        dark: NSColor(calibratedRed: 0.92, green: 0.80, blue: 0.55, alpha: 1),
        light: NSColor(calibratedRed: 0.52, green: 0.36, blue: 0.02, alpha: 1))
    static let accent = dynamic(
        dark: NSColor(calibratedRed: 0.53, green: 0.75, blue: 0.82, alpha: 1),
        light: NSColor(calibratedRed: 0.10, green: 0.40, blue: 0.52, alpha: 1))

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
    static let rowHeight: CGFloat = 44
    static let sectionRadius: CGFloat = 16
    static let sectionPadding: CGFloat = 16
    static let innerRadius: CGFloat = sectionRadius - 8
    static let windowInset: CGFloat = 16
}

/// A grouped section: header plus rows on a layered surface.
final class SettingsSectionView: NSView {
    let rows = NSStackView()

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        let header = NSTextField(labelWithString: title)
        header.font = SettingsStyle.titleFont
        header.textColor = SettingsStyle.primaryText
        header.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(rows)
        let pad = SettingsStyle.sectionPadding
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            header.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -pad),
            rows.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad + 4),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = SettingsStyle.sectionRadius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = SettingsStyle.sectionSurface.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = SettingsStyle.sectionBorder.cgColor
    }

    func add(_ view: NSView) {
        rows.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }
}

enum SettingsForm {
    static func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.font = SettingsStyle.bodyFont
        l.textColor = SettingsStyle.primaryText
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: SettingsStyle.labelWidth).isActive = true
        return l
    }

    /// One form row: right-aligned label column, controls starting on the control column.
    /// A nil label leaves the label column empty so the controls still start in the control column.
    static func row(_ label: String?, _ controls: [NSView], height: CGFloat = SettingsStyle.rowHeight) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let l = self.label(label ?? "")
        row.addSubview(l)
        let group = NSStackView(views: controls)
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = 8
        group.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(group)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
            l.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            l.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            group.leadingAnchor.constraint(equalTo: l.trailingAnchor, constant: SettingsStyle.columnGap),
            group.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
            group.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            group.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 2),
            group.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -2),
        ])
        return row
    }

    /// Helper text under the control column, secondary grey, capped at the helper max width.
    static func helper(_ text: String) -> (row: NSView, label: NSTextField) {
        let h = NSTextField(wrappingLabelWithString: text)
        h.font = SettingsStyle.helperFont
        h.textColor = SettingsStyle.secondaryText
        h.maximumNumberOfLines = 0
        return (helperView(h), h)
    }

    static func helperView(_ view: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        let leading = SettingsStyle.labelWidth + SettingsStyle.columnGap
        let width = view.widthAnchor.constraint(equalToConstant: SettingsStyle.helperMaxWidth)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: leading),
            view.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
            view.widthAnchor.constraint(lessThanOrEqualToConstant: SettingsStyle.helperMaxWidth),
            width,
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 2),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
        ])
        return row
    }

    /// A block filling the control column.
    static func controlBlock(_ view: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: SettingsStyle.labelWidth + SettingsStyle.columnGap),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 4),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -4),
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
        layer?.cornerRadius = SettingsStyle.innerRadius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = SettingsStyle.fieldSurface.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = SettingsStyle.fieldBorder.cgColor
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
