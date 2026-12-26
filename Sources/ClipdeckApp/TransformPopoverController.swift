import AppKit
import ClipdeckCore

public final class TransformPopoverController {
    private var panel: NSPanel?
    private var rows: [TransformRowView] = []
    private var outputs: [String] = []
    private var selectedIndex = 0
    private var onApply: ((String) -> Void)?
    public var isVisible: Bool { panel?.isVisible == true }

    public func toggle(for item: ClipItem, above drawerFrame: NSRect, onApply: @escaping (String) -> Void) {
        if isVisible {
            dismiss()
            return
        }
        show(for: item, above: drawerFrame, onApply: onApply)
    }

    public func show(for item: ClipItem, above drawerFrame: NSRect, onApply: @escaping (String) -> Void) {
        dismiss()
        let transforms = TextTransforms.applicableTransforms(for: item.textContent)
        guard !transforms.isEmpty else { return }
        rows = []
        outputs = transforms.map(\.output)
        selectedIndex = 0
        self.onApply = onApply

        let width: CGFloat = 420
        let height: CGFloat = min(360, CGFloat(transforms.count) * 48 + 56)
        let x = drawerFrame.midX - width / 2
        let y = drawerFrame.maxY + 12
        let rect = NSRect(x: x, y: y, width: width, height: height)

        let p = NSPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let glass = GlassSurfaceView(cornerRadius: 16)
        glass.frame = NSRect(origin: .zero, size: rect.size)
        p.contentView = glass

        let content = glass.contentContainer

        let headerLbl = NSTextField(labelWithString: "")
        headerLbl.attributedStringValue = NordTheme.trackedMicroLabel("TRANSFORM & PASTE · ⌘K", color: NordTheme.frostCyan, size: 10)
        headerLbl.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = CircularGlassButton(symbolName: "xmark", size: 22, iconPointSize: 9.5, tooltip: "Close")
        closeBtn.onClick = { [weak self] in self?.dismiss() }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        for entry in transforms {
            let row = TransformRowView(kind: entry.kind, preview: entry.output) { [weak self] in
                self?.dismiss()
                onApply(entry.output)
            }
            rows.append(row)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: width - 24).isActive = true
        }

        let doc = FlippedDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalToConstant: width - 4)
        ])
        scroll.documentView = doc

        content.addSubview(headerLbl)
        content.addSubview(closeBtn)
        content.addSubview(scroll)

        NSLayoutConstraint.activate([
            headerLbl.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            headerLbl.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),

            closeBtn.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: closeBtn.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        p.orderFront(nil)
        panel = p
        refreshSelection()
    }

    public func moveSelection(delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + delta, 0), rows.count - 1)
        refreshSelection()
    }

    public func applySelected() {
        guard outputs.indices.contains(selectedIndex) else { return }
        let output = outputs[selectedIndex]
        let apply = onApply
        dismiss()
        apply?(output)
    }

    private func refreshSelection() {
        for (index, row) in rows.enumerated() {
            row.setHighlighted(index == selectedIndex)
        }
    }

    public func contains(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(point)
    }

    public func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class TransformRowView: FirstClickView {
    private var isHovered = false
    private var isHighlighted = false

    func setHighlighted(_ highlighted: Bool) {
        isHighlighted = highlighted
        updateStyle()
    }
    private var tracking: NSTrackingArea?
    private let onClick: () -> Void

    init(kind: TransformKind, preview: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: kind.title)
        title.font = NordTheme.sansFont(size: 11.5, weight: .semibold)
        title.textColor = NordTheme.primaryText
        title.translatesAutoresizingMaskIntoConstraints = false

        let oneLine = preview.replacingOccurrences(of: "\n", with: " ↵ ")
        let sub = NSTextField(labelWithString: String(oneLine.prefix(64)))
        sub.font = NordTheme.monoFont(size: 10.0)
        sub.textColor = NordTheme.secondaryText
        sub.lineBreakMode = .byTruncatingTail
        sub.translatesAutoresizingMaskIntoConstraints = false

        addSubview(title)
        addSubview(sub)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            sub.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            sub.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateStyle()
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) { onClick() }
    }

    private func updateStyle() {
        layer?.backgroundColor = ((isHovered || isHighlighted) ? NordTheme.cardSelected : NordTheme.cardIdle).cgColor
        layer?.borderColor = ((isHovered || isHighlighted) ? NordTheme.cardBorderSelected : NordTheme.cardBorderIdle).cgColor
    }
}
