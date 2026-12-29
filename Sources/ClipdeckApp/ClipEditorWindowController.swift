import AppKit
import ClipdeckCore

/// Solid-surface editor for creating (#33) and editing (#34) text and link clips.
/// Validation and save failures stay inline; the draft is only discarded by Cancel or closing the window.
final class ClipEditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    enum Mode {
        case create(pinboardID: String?)
        case edit(ClipItem)
    }

    /// Called on the main thread after a save with the clip to select and the undo entry to record, if any.
    var onSaved: ((_ clipID: String, _ pinboardID: String?, _ undo: ClipUndoEntry?) -> Void)?
    var onClose: (() -> Void)?

    private let store: DatabaseStore
    private let mode: Mode
    private let kindControl = NSSegmentedControl(labels: ["Text", "Link"], trackingMode: .selectOne, target: nil, action: nil)
    private let formatBar = NSStackView()
    private let textBox = SettingsTextBox()
    private let textScroll = NSTextView.scrollableTextView()
    // scrollableTextView always installs an NSTextView as its document view.
    private var textView: NSTextView { textScroll.documentView as! NSTextView }
    private let urlField = NSTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let aiStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let aiPreviewLabel = NSTextField(wrappingLabelWithString: "")
    private let aiPreviewBar = NSStackView()
    private let aiBar = NSStackView()
    private var aiPendingResult: String?
    private var aiTask: Task<Void, Never>?
    private let writingRunner = WritingRunner(engine: OnDeviceWritingEngine())
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private var textEdited = false
    private var isSaving = false

    private static let bodyAttributes: [NSAttributedString.Key: Any] = [
        .font: SettingsStyle.bodyFont,
        .foregroundColor: NSColor.textColor
    ]

    init(store: DatabaseStore, mode: Mode) {
        self.store = store
        self.mode = mode
        let isEditingLink: Bool = {
            if case .edit(let item) = mode { return item.kind == .link }
            return false
        }()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: isEditingLink ? 156 : 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = true
        window.backgroundColor = SettingsStyle.windowBackground
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.minSize = NSSize(width: 420, height: isEditingLink ? 136 : 300)
        super.init(window: window)
        window.delegate = self
        switch mode {
        case .create: window.title = "New Clip"
        case .edit(let item): window.title = item.kind == .link ? "Edit Link" : "Edit Clip"
        }
        buildUI()
        loadContent()
        window.center()
    }

    required init?(coder: NSCoder) { nil }

#if DEBUG
    func triggerAuditProofread() { runAI(.proofread) }
#endif

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(inputView)
    }

    private var inputView: NSView {
        isLinkMode ? urlField : textView
    }

    private var isLinkMode: Bool {
        switch mode {
        case .create: return kindControl.selectedSegment == 1
        case .edit(let item): return item.kind == .link
        }
    }

    // MARK: - Layout

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let pad = SettingsStyle.windowInset

        kindControl.selectedSegment = 0
        kindControl.target = self
        kindControl.action = #selector(kindChanged)
        kindControl.setAccessibilityLabel("Clip kind")

        formatBar.orientation = .horizontal
        formatBar.spacing = 4
        formatBar.addArrangedSubview(formatButton("bold", "Bold (⌘B)", "b", #selector(toggleBold)))
        formatBar.addArrangedSubview(formatButton("italic", "Italic (⌘I)", "i", #selector(toggleItalic)))
        formatBar.addArrangedSubview(formatButton("underline", "Underline (⌘U)", "u", #selector(toggleUnderline)))
        formatBar.addArrangedSubview(formatButton("link", "Link (⌘K)", "k", #selector(addLink)))

        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 12
        if case .create = mode { header.addArrangedSubview(kindControl) }
        header.addArrangedSubview(formatBar)

        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesAdaptiveColorMappingForDarkAppearance = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.drawsBackground = false
        textView.typingAttributes = Self.bodyAttributes
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.delegate = self
        if #available(macOS 15.1, *) {
            textView.writingToolsBehavior = .complete
        }
        textView.setAccessibilityLabel("Clip text")

        let scroll = textScroll
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        textBox.wantsLayer = true
        textBox.translatesAutoresizingMaskIntoConstraints = false
        textBox.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: textBox.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: textBox.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: textBox.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: textBox.bottomAnchor, constant: -4),
            textBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 160)
        ])

        urlField.placeholderString = "https://example.com"
        urlField.font = SettingsStyle.bodyFont
        urlField.delegate = self
        urlField.setAccessibilityLabel("Link URL")

        errorLabel.font = SettingsStyle.helperFont
        errorLabel.textColor = SettingsStyle.warning
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.toolTip = "Save (⌘↩)"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        // AI Writing bar (#45)
        let avail = writingRunner.engine.availability()
        let proofBtn = NSButton(title: "Proofread", target: self, action: #selector(runProofread))
        let rewriteBtn = NSButton(title: "Rewrite", target: self, action: #selector(runRewrite))
        let toneBtn = NSButton(title: "Concise", target: self, action: #selector(runConcise))
        for b in [proofBtn, rewriteBtn, toneBtn] {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.isEnabled = avail.isAvailable
        }
        aiStatusLabel.font = SettingsStyle.helperFont
        aiStatusLabel.textColor = SettingsStyle.secondaryText
        if case .unavailable(let reason) = avail {
            aiStatusLabel.stringValue = reason
        } else {
            aiStatusLabel.stringValue = "On-device Apple Intelligence"
        }
        aiBar.orientation = .horizontal
        aiBar.spacing = 6
        aiBar.alignment = .centerY
        for v in [proofBtn, rewriteBtn, toneBtn, aiStatusLabel] { aiBar.addArrangedSubview(v) }

        aiPreviewLabel.font = SettingsStyle.bodyFont
        aiPreviewLabel.textColor = SettingsStyle.primaryText
        aiPreviewLabel.maximumNumberOfLines = 4
        let applyAI = NSButton(title: "Apply", target: self, action: #selector(applyAIPreview))
        applyAI.bezelStyle = .rounded; applyAI.controlSize = .small
        let cancelAI = NSButton(title: "Discard", target: self, action: #selector(cancelAIPreview))
        cancelAI.bezelStyle = .rounded; cancelAI.controlSize = .small
        aiPreviewBar.orientation = .vertical
        aiPreviewBar.alignment = .leading
        aiPreviewBar.spacing = 6
        let previewBtns = NSStackView(views: [applyAI, cancelAI])
        previewBtns.orientation = .horizontal; previewBtns.spacing = 6
        aiPreviewBar.addArrangedSubview(aiPreviewLabel)
        aiPreviewBar.addArrangedSubview(previewBtns)
        aiPreviewBar.isHidden = true

        let stack = NSStackView(views: [header, aiBar, aiPreviewBar, textBox, urlField, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: pad),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -pad),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: pad),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -pad),
            textBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            urlField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        textBox.setContentHuggingPriority(.defaultLow, for: .vertical)
        updateModeVisibility()
    }

    private func formatButton(_ symbol: String, _ tooltip: String, _ key: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .rounded
        button.toolTip = tooltip
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = [.command]
        button.setAccessibilityLabel(tooltip)
        return button
    }

    private func loadContent() {
        guard case .edit(let item) = mode else { return }
        if item.kind == .link {
            urlField.stringValue = item.textContent
            return
        }
        textView.textStorage?.setAttributedString(Self.attributedContent(of: item))
    }

    private static func attributedContent(of item: ClipItem) -> NSAttributedString {
        if let rtf = item.rtfData, let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return attributed
        }
        if let html = item.htmlData,
           let attributed = NSAttributedString(html: Data(html.utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil) {
            return attributed
        }
        return NSAttributedString(string: item.textContent, attributes: bodyAttributes)
    }

    private func updateModeVisibility() {
        let link = isLinkMode
        textBox.isHidden = link
        formatBar.isHidden = link
        aiBar.isHidden = link
        if link { aiPreviewBar.isHidden = true }
        urlField.isHidden = !link
    }

    // MARK: - Actions

    @objc private func kindChanged() {
        if isLinkMode, urlField.stringValue.isEmpty {
            urlField.stringValue = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        updateModeVisibility()
        showError(nil)
        window?.makeFirstResponder(inputView)
    }

    @objc private func toggleBold() { toggleTrait(.boldFontMask) }
    @objc private func toggleItalic() { toggleTrait(.italicFontMask) }

    @objc private func toggleUnderline() {
        guard !isLinkMode else { return }
        window?.makeFirstResponder(textView)
        textView.underline(nil)
    }

    private func toggleTrait(_ trait: NSFontTraitMask) {
        guard !isLinkMode, let storage = textView.textStorage else { return }
        window?.makeFirstResponder(textView)
        let manager = NSFontManager.shared
        let fallback = SettingsStyle.bodyFont
        let range = textView.selectedRange()
        func converted(_ font: NSFont, removing: Bool) -> NSFont {
            removing ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
        }
        guard range.length > 0 else {
            let font = textView.typingAttributes[.font] as? NSFont ?? fallback
            textView.typingAttributes[.font] = converted(font, removing: manager.traits(of: font).contains(trait))
            return
        }
        let first = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? fallback
        let removing = manager.traits(of: first).contains(trait)
        guard textView.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            storage.addAttribute(.font, value: converted(value as? NSFont ?? fallback, removing: removing), range: subrange)
        }
        storage.endEditing()
        textView.didChangeText()
    }

    @objc private func addLink() {
        guard !isLinkMode, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Add Link"
        alert.informativeText = "Links the selected text, or inserts the URL when nothing is selected."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = "https://example.com"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        let range = textView.selectedRange()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let draft = try? ClipDraft.link(input.stringValue), let url = URL(string: draft.textContent) else {
                self.showError(ClipDraftError.invalidURL)
                return
            }
            self.applyLink(url, text: draft.textContent, to: range)
        }
    }

    private func applyLink(_ url: URL, text: String, to range: NSRange) {
        guard let storage = textView.textStorage else { return }
        window?.makeFirstResponder(textView)
        if range.length > 0 {
            guard textView.shouldChangeText(in: range, replacementString: nil) else { return }
            storage.addAttribute(.link, value: url, range: range)
        } else {
            guard textView.shouldChangeText(in: range, replacementString: text) else { return }
            var attributes = textView.typingAttributes
            attributes[.link] = url
            storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: attributes))
        }
        textView.didChangeText()
        showError(nil)
    }


    @objc private func runProofread() { runAI(.proofread) }
    @objc private func runRewrite() { runAI(.rewrite) }
    @objc private func runConcise() { runAI(.concise) }

    private func runAI(_ action: WritingAction) {
        aiTask?.cancel()
        let source = textView.string
        aiStatusLabel.stringValue = "Running \(action.title)…"
        aiPreviewBar.isHidden = true
        aiPendingResult = nil
        let runner = writingRunner
        aiTask = Task { @MainActor [weak self] in
            do {
                let output = try await runner.run(source, action: action)
                guard let self, !Task.isCancelled else { return }
                self.aiPendingResult = output
                self.aiPreviewLabel.stringValue = output
                self.aiPreviewBar.isHidden = false
                self.aiStatusLabel.stringValue = "Preview ready — Apply or Discard"
            } catch {
                guard let self else { return }
                self.aiStatusLabel.stringValue = error.localizedDescription
            }
        }
    }

    @objc private func applyAIPreview() {
        guard let next = aiPendingResult else { return }
        let full = NSRange(location: 0, length: textView.string.utf16.count)
        if textView.shouldChangeText(in: full, replacementString: next) {
            textView.replaceCharacters(in: full, with: next)
            textView.didChangeText()
        }
        aiPendingResult = nil
        aiPreviewBar.isHidden = true
        aiStatusLabel.stringValue = "Applied (⌘Z to undo)"
    }

    @objc private func cancelAIPreview() {
        aiTask?.cancel()
        aiPendingResult = nil
        aiPreviewBar.isHidden = true
        aiStatusLabel.stringValue = "Cancelled"
    }

    @objc private func cancel() {
        close()
    }

    @objc private func save() {
        guard !isSaving else { return }
        let draft: ClipDraft
        do {
            draft = try makeDraft()
        } catch {
            showError(error)
            return
        }
        if case .edit = mode, !isLinkMode, !textEdited {
            close()
            return
        }
        isSaving = true
        saveButton.isEnabled = false
        showError(nil)
        let store = self.store
        let mode = self.mode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Self.persist(draft, mode: mode, store: store) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSaving = false
                self.saveButton.isEnabled = true
                switch result {
                case .success(let saved):
                    self.onSaved?(saved.clipID, saved.pinboardID, saved.undo)
                    self.close()
                case .failure(let error):
                    self.showError(error)
                }
            }
        }
    }

    private static func persist(_ draft: ClipDraft, mode: Mode, store: DatabaseStore) throws -> (clipID: String, pinboardID: String?, undo: ClipUndoEntry?) {
        switch mode {
        case .create(let pinboardID):
            let saved = try store.insertOrBump(draft.makeItem())
            guard let pinboardID else { return (saved.id, nil, nil) }
            try store.assign(clipID: saved.id, toPinboard: pinboardID)
            // The pinboard holds its own copy; select that one when the drawer shows the pinboard.
            let copy = try store.fetchClips(query: ClipQuery(pinboardID: pinboardID, limit: 500))
                .first { $0.kind == draft.kind && $0.textContent == draft.textContent }
            return (copy?.id ?? saved.id, pinboardID, nil)
        case .edit(let original):
            guard let current = try store.getClip(id: original.id) else { throw ClipRestoreError.clipMissing }
            guard !draft.matches(current) else { return (current.id, nil, nil) }
            try store.updateClipContent(clipID: current.id, draft: draft)
            return (current.id, nil, .editContent(previous: current))
        }
    }

    private func makeDraft() throws -> ClipDraft {
        if isLinkMode { return try ClipDraft.link(urlField.stringValue) }
        let attributed = textView.attributedString()
        let fullRange = NSRange(location: 0, length: attributed.length)
        var keepsFormatting = Self.hasFormatting(attributed)
        if case .edit(let item) = mode, item.hasRichFormatting { keepsFormatting = true }
        guard keepsFormatting else { return try ClipDraft.text(attributed.string) }
        let rtf = textView.rtf(from: fullRange)
        let html = (try? attributed.data(from: fullRange, documentAttributes: [.documentType: NSAttributedString.DocumentType.html]))
            .flatMap { String(data: $0, encoding: .utf8) }
        return try ClipDraft.text(attributed.string, rtfData: rtf, htmlData: html)
    }

    /// Plain typing in the editor font is stored as plain text only.
    private static func hasFormatting(_ attributed: NSAttributedString) -> Bool {
        var found = false
        let manager = NSFontManager.shared
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, _, stop in
            let underline = (attributes[.underlineStyle] as? Int ?? 0) != 0
            let strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
            let traits = (attributes[.font] as? NSFont).map { manager.traits(of: $0) } ?? []
            if attributes[.link] != nil || underline || strike || traits.contains(.boldFontMask) || traits.contains(.italicFontMask) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private func showError(_ error: Error?) {
        errorLabel.stringValue = error?.localizedDescription ?? ""
        errorLabel.isHidden = error == nil
    }

    // MARK: - Delegates

    func textDidChange(_ notification: Notification) {
        textEdited = true
        if !errorLabel.isHidden { showError(nil) }
    }

    func controlTextDidChange(_ obj: Notification) {
        if !errorLabel.isHidden { showError(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
