import AppKit
import ClipdeckCore

/// Solid-surface editor for color clips (#37): swatch preview, system color panel, eyedropper and a HEX field.
/// An invalid HEX value shows an inline error and keeps the window open.
final class ColorEditorWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    /// Called on the main thread after a save with the clip id and the undo entry to record, if any.
    var onSaved: ((_ clipID: String, _ undo: ClipUndoEntry?) -> Void)?
    var onClose: (() -> Void)?

    private let store: DatabaseStore
    private let original: ClipItem
    private let swatch = NSView()
    private let colorWell = NSColorWell(style: .expanded)
    private let hexField = NSTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let sampler = NSColorSampler()
    private var isSaving = false

    init(store: DatabaseStore, item: ClipItem) {
        self.store = store
        self.original = item
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Edit Color"
        window.isOpaque = true
        window.backgroundColor = SettingsStyle.windowBackground
        window.isReleasedWhenClosed = false
        window.level = .floating
        super.init(window: window)
        window.delegate = self
        buildUI()
        let hex = initialHex ?? "#000000"
        hexField.stringValue = hex
        apply(hex: hex, updateField: false)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    private var initialHex: String? {
        ColorValidator.normalizedHex(original.colorHex ?? original.textContent)
    }

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(hexField)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let pad = SettingsStyle.windowInset

        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = SettingsStyle.innerRadius
        swatch.layer?.cornerCurve = .continuous
        swatch.layer?.borderWidth = 1
        swatch.layer?.borderColor = SettingsStyle.fieldBorder.cgColor
        swatch.setAccessibilityElement(true)
        swatch.setAccessibilityRole(.image)
        swatch.translatesAutoresizingMaskIntoConstraints = false

        colorWell.target = self
        colorWell.action = #selector(colorWellChanged)
        colorWell.setAccessibilityLabel("Color")

        let eyedropper = NSButton(
            image: NSImage(systemSymbolName: "eyedropper", accessibilityDescription: "Eyedropper") ?? NSImage(),
            target: self,
            action: #selector(pickFromScreen)
        )
        eyedropper.bezelStyle = .rounded
        eyedropper.imagePosition = .imageLeading
        eyedropper.title = "Eyedropper"
        eyedropper.toolTip = "Pick a color from the screen"

        hexField.font = SettingsStyle.monoFont
        hexField.placeholderString = "#88C0D0"
        hexField.delegate = self
        hexField.setAccessibilityLabel("HEX color")
        SettingsForm.fixedWidth(hexField, 120)

        let controls = NSStackView(views: [colorWell, eyedropper, hexField])
        controls.orientation = .horizontal
        controls.spacing = 8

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
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [swatch, controls, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: pad),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -pad),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: pad),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -pad),
            swatch.widthAnchor.constraint(equalTo: stack.widthAnchor),
            swatch.heightAnchor.constraint(equalToConstant: 120),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    // MARK: - Color sync

    private func apply(hex: String, updateField: Bool) {
        guard let color = Self.color(fromHex: hex) else { return }
        swatch.layer?.backgroundColor = color.cgColor
        swatch.setAccessibilityLabel("Preview \(hex)")
        colorWell.color = color
        if updateField { hexField.stringValue = hex }
        showError(nil)
    }

    private func apply(color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return }
        let hex = ColorValidator.hex(
            red: Double(rgb.redComponent),
            green: Double(rgb.greenComponent),
            blue: Double(rgb.blueComponent),
            alpha: Double(rgb.alphaComponent)
        )
        apply(hex: hex, updateField: true)
    }

    private static func color(fromHex hex: String) -> NSColor? {
        guard let value = ColorParser.parse(hex) else { return nil }
        return NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: value.alpha)
    }

    @objc private func colorWellChanged() {
        apply(color: colorWell.color)
    }

    @objc private func pickFromScreen() {
        sampler.show { [weak self] color in
            guard let self, let color else { return }
            self.apply(color: color)
            self.window?.makeKeyAndOrderFront(nil)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let hex = ColorValidator.normalizedHex(hexField.stringValue) {
            apply(hex: hex, updateField: false)
        } else {
            showError(ClipDraftError.invalidColor)
        }
    }

    // MARK: - Save

    @objc private func cancel() {
        close()
    }

    @objc private func save() {
        guard !isSaving else { return }
        let draft: ClipDraft
        do {
            draft = try ClipDraft.color(hexField.stringValue)
        } catch {
            showError(error)
            return
        }
        // An untouched rgb()/hsl() clip keeps its original text.
        if draft.textContent == initialHex {
            close()
            return
        }
        isSaving = true
        saveButton.isEnabled = false
        let store = self.store
        let clipID = original.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () -> ClipUndoEntry? in
                guard let current = try store.getClip(id: clipID) else { throw ClipRestoreError.clipMissing }
                guard !draft.matches(current) else { return nil }
                try store.updateClipContent(clipID: clipID, draft: draft)
                return .editContent(previous: current)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSaving = false
                self.saveButton.isEnabled = true
                switch result {
                case .success(let undo):
                    self.onSaved?(clipID, undo)
                    self.close()
                case .failure(let error):
                    self.showError(error)
                }
            }
        }
    }

    private func showError(_ error: Error?) {
        errorLabel.stringValue = error?.localizedDescription ?? ""
        errorLabel.isHidden = error == nil
    }

    func windowWillClose(_ notification: Notification) {
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
        colorWell.deactivate()
        onClose?()
    }
}
