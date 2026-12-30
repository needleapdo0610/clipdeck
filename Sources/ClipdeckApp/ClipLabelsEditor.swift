import AppKit
import ClipdeckCore

/// Borderless panel that takes keyboard focus without activating the app, so text fields work over other apps.
private final class LabelsEditorPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Clipdeck has no main menu, so standard editing shortcuts are routed here by hardware key code (layout and IME independent).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            let selector: Selector?
            switch event.keyCode {
            case 9: selector = #selector(NSText.paste(_:))
            case 8: selector = #selector(NSText.copy(_:))
            case 7: selector = #selector(NSText.cut(_:))
            case 0: selector = #selector(NSText.selectAll(_:))
            case 6: firstResponder?.undoManager?.undo(); return true
            default: selector = nil
            }
            if let selector, NSApp.sendAction(selector, to: nil, from: self) { return true }
        } else if flags == [.command, .shift], event.keyCode == 6 {
            firstResponder?.undoManager?.redo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// One removable keyword chip.
private final class KeywordChipView: NSView {
    init(keyword: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous

        let label = NSTextField(labelWithString: keyword)
        label.font = NordTheme.sansFont(size: 11, weight: .medium)
        label.textColor = NordTheme.primaryText
        label.lineBreakMode = .byTruncatingTail
        label.frame.origin = NSPoint(x: 6, y: 2)
        label.sizeToFit()
        label.frame.size.width = min(label.frame.width, KeywordFlowView.maxChipTextWidth)

        let remove = NSButton(title: "", target: self, action: #selector(removeTapped))
        remove.isBordered = false
        remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove keyword")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        remove.contentTintColor = NordTheme.secondaryText
        remove.toolTip = "Remove"
        remove.frame = NSRect(x: label.frame.maxX + 2, y: 2, width: 14, height: 16)

        addSubview(label)
        addSubview(remove)
        frame.size = NSSize(width: remove.frame.maxX + 3, height: 20)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private let onRemove: () -> Void
    @objc private func removeTapped() { onRemove() }
}

/// Wraps keyword chips onto as many rows as needed inside a fixed width.
private final class KeywordFlowView: NSView {
    static let maxChipTextWidth: CGFloat = 200
    private let spacing: CGFloat = 4
    private let width: CGFloat

    init(width: CGFloat) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    func setChips(_ chips: [NSView]) {
        subviews.forEach { $0.removeFromSuperview() }
        chips.forEach { addSubview($0) }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: placeChips(apply: false))
    }

    override func layout() {
        super.layout()
        _ = placeChips(apply: true)
    }

    @discardableResult
    private func placeChips(apply: Bool) -> CGFloat {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for chip in subviews {
            let size = chip.frame.size
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            if apply { chip.frame.origin = NSPoint(x: x, y: y) }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return subviews.isEmpty ? 0 : y + rowHeight
    }
}

/// Small key panel anchored to a card for editing its custom title and keywords.
final class ClipLabelsEditorController: NSObject, NSTextFieldDelegate {
    private static let width: CGFloat = 280
    private static let inset: CGFloat = 14

    private let panel = LabelsEditorPanel(
        contentRect: NSRect(x: 0, y: 0, width: ClipLabelsEditorController.width, height: 160),
        styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
        backing: .buffered,
        defer: true
    )
    private let titleField = NSTextField()
    private let keywordField = NSTextField()
    private let chipsView = KeywordFlowView(width: ClipLabelsEditorController.width - ClipLabelsEditorController.inset * 2)
    private let chipsHeight: NSLayoutConstraint
    private var content = NSView()
    private var keywords: [String] = []
    private var onSave: ((String?, [String]) -> Void)?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?

    /// Called after the editor closes for any reason, so the owner can take keyboard focus back.
    var onClose: (() -> Void)?

    var isShown: Bool { panel.isVisible }
    var windowFrame: NSRect { panel.isVisible ? panel.frame : .zero }

    override init() {
        chipsHeight = chipsView.heightAnchor.constraint(equalToConstant: 0)
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onCancel = { [weak self] in self?.dismiss() }

        let glass = GlassSurfaceView(cornerRadius: 14)
        content = buildContent()
        glass.contentContainer.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor),
            content.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            content.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor)
        ])
        panel.contentView = glass
    }

    func show(for item: ClipItem, anchoredTo card: NSView, onSave: @escaping (String?, [String]) -> Void) {
        dismiss(notify: false)
        self.onSave = onSave
        keywords = item.keywords
        titleField.stringValue = item.displayCustomTitle ?? ""
        keywordField.stringValue = ""
        rebuildChips()
        place(above: card)

        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(titleField)
        titleField.currentEditor()?.selectAll(nil)
        installMonitors()
    }

    func dismiss() {
        dismiss(notify: true)
    }

    private func dismiss(notify: Bool) {
        removeMonitors()
        guard panel.isVisible else { return }
        onSave = nil
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if notify { onClose?() }
    }

    // MARK: - Layout

    private func buildContent() -> NSView {
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: "")
        header.attributedStringValue = NordTheme.trackedMicroLabel("TITLE & KEYWORDS", color: NordTheme.glassPlaceholder, size: 9.5)

        configure(titleField, placeholder: "Title", size: 13, weight: .semibold)
        configure(keywordField, placeholder: "Add keywords, separated by commas", size: 11.5, weight: .regular)
        titleField.nextKeyView = keywordField
        keywordField.nextKeyView = titleField

        let titleBox = fieldBox(titleField, height: 28)
        let keywordBox = fieldBox(keywordField, height: 24)

        let hint = NSTextField(labelWithString: "⏎ Save   ·   Esc Cancel")
        hint.font = NordTheme.monoFont(size: 9.5, weight: .regular)
        hint.textColor = NordTheme.glassPlaceholder

        for view in [header, titleBox, chipsView, keywordBox, hint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let inset = Self.inset
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: Self.width),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),

            titleBox.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            titleBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            titleBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),

            chipsView.topAnchor.constraint(equalTo: titleBox.bottomAnchor, constant: 10),
            chipsView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            chipsView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            chipsHeight,

            keywordBox.topAnchor.constraint(equalTo: chipsView.bottomAnchor, constant: 6),
            keywordBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            keywordBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),

            hint.topAnchor.constraint(equalTo: keywordBox.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        return content
    }

    private func configure(_ field: NSTextField, placeholder: String, size: CGFloat, weight: NSFont.Weight) {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NordTheme.sansFont(size: size, weight: weight)
        field.textColor = NordTheme.primaryText
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: NordTheme.glassPlaceholder, .font: NordTheme.sansFont(size: size, weight: .regular)]
        )
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
    }

    private func fieldBox(_ field: NSTextField, height: CGFloat) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        box.layer?.cornerRadius = 7
        box.layer?.cornerCurve = .continuous
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NordTheme.hairline.cgColor
        box.addSubview(field)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: height),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
        return box
    }

    /// Positions the panel just above the card, kept on the card's screen.
    private func place(above card: NSView) {
        content.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: content.fittingSize.height)
        var origin = NSPoint(x: 0, y: 0)
        if let window = card.window {
            let cardRect = window.convertToScreen(card.convert(card.bounds, to: nil))
            origin = NSPoint(x: cardRect.midX - size.width / 2, y: cardRect.maxY + 8)
            if let visible = window.screen?.visibleFrame {
                origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
                origin.y = min(origin.y, visible.maxY - size.height - 8)
            }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Grows or shrinks the panel upward from its bottom edge after the chip rows change.
    private func resizeToFit() {
        guard panel.isVisible else { return }
        content.layoutSubtreeIfNeeded()
        let height = content.fittingSize.height
        guard height > 0, abs(height - panel.frame.height) > 0.5 else { return }
        var frame = panel.frame
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    // MARK: - Keywords

    private func rebuildChips() {
        let chips = keywords.enumerated().map { index, keyword in
            KeywordChipView(keyword: keyword) { [weak self] in self?.removeKeyword(at: index) }
        }
        chipsView.setChips(chips)
        chipsHeight.constant = chipsView.intrinsicContentSize.height
        resizeToFit()
    }

    private func addKeywords(_ new: [String]) {
        let merged = ClipLabels.normalize(keywords + new)
        guard merged != keywords else { return }
        keywords = merged
        rebuildChips()
    }

    private func removeKeyword(at index: Int) {
        guard keywords.indices.contains(index) else { return }
        keywords.remove(at: index)
        rebuildChips()
    }

    private func commitPendingKeyword() {
        let pending = ClipLabels.parseKeywords(keywordField.stringValue)
        keywordField.stringValue = ""
        addKeywords(pending)
    }

    private func save() {
        commitPendingKeyword()
        let title = titleField.stringValue
        let saved = keywords
        let handler = onSave
        dismiss()
        handler?(title, saved)
    }

    private func hasMarkedText(_ field: NSTextField) -> Bool {
        (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === keywordField, !hasMarkedText(keywordField) else { return }
        let split = ClipLabels.splitFinishedKeywords(keywordField.stringValue)
        guard split.pending != keywordField.stringValue else { return }
        keywordField.stringValue = split.pending
        addKeywords(split.finished)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let field = control as? NSTextField else { return false }
        let keyCode: UInt16
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)): keyCode = 36
        case #selector(NSResponder.cancelOperation(_:)): keyCode = 53
        case #selector(NSResponder.deleteBackward(_:)): keyCode = 51
        default: return false
        }
        let action = ClipLabels.editorKey(
            keyCode: keyCode,
            isKeywordField: field === keywordField,
            fieldIsEmpty: field.stringValue.isEmpty,
            hasMarkedText: textView.hasMarkedText()
        )
        switch action {
        case .save: save()
        case .cancel: dismiss()
        case .commitToken: commitPendingKeyword()
        case .deleteLastChip:
            guard !keywords.isEmpty else { return false }
            removeKeyword(at: keywords.count - 1)
        case .passThrough: return false
        }
        return true
    }

    // MARK: - Click outside

    private func installMonitors() {
        removeMonitors()
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, self.panel.isVisible, event.window !== self.panel {
                self.dismiss()
            }
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
            self.dismiss()
        }
    }

    private func removeMonitors() {
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }
}
