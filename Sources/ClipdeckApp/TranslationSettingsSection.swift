import AppKit
import ClipdeckCore

/// The TRANSLATION section of Settings. Owns its controls and persists TranslationSettings separately.

final class TranslationSettingsSection: NSObject, NSTextFieldDelegate {
    private(set) var settings = TranslationSettings.load()
    private let onShortcutChanged: () -> Void
    private let languageA = NSPopUpButton()
    private let languageB = NSPopUpButton()
    private let enginePopup = NSPopUpButton()
    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let keyField = NSSecureTextField()
    private let keyStatus = NSTextField(labelWithString: "")
    private let recorder: ShortcutRecorderControl
    private let warning = NSTextField(labelWithString: "")
    private let providerRows = NSStackView()
    private let testButton = NSButton(title: "Test", target: nil, action: nil)
    private var testTask: Task<Void, Never>?
    private let baseURLRow = NSStackView()

    init(onShortcutChanged: @escaping () -> Void) {
        self.onShortcutChanged = onShortcutChanged
        recorder = ShortcutRecorderControl(shortcut: TranslationSettings.load().shortcut)
        super.init()
    }

    var labelColumnWidth: CGFloat = 150
    var contentWidth: CGFloat = 492
    var controlWidth: CGFloat = 250
    private let presetPopup = NSPopUpButton()
    private weak var privacyNote: NSTextField?
    private var warningRow = NSStackView()

    static let presets: [(title: String, engine: TranslationEngine, baseURL: String, model: String)] = [
        ("Apple On-Device", .onDevice, "", ""),
        ("OpenAI", .openAICompatible, "https://api.openai.com/v1", "gpt-4o-mini"),
        ("Groq", .openAICompatible, "https://api.groq.com/openai/v1", "llama-3.1-8b-instant"),
        ("OpenRouter", .openAICompatible, "https://openrouter.ai/api/v1", "openai/gpt-4o-mini"),
        ("Anthropic", .anthropic, "", "claude-haiku-4-5"),
        ("Gemini", .gemini, "", "gemini-2.5-flash-lite"),
    ]

    private func formLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.textColor = NordTheme.primaryText
        l.font = NSFont.systemFont(ofSize: 13)
        l.widthAnchor.constraint(equalToConstant: labelColumnWidth).isActive = true
        return l
    }

    private func formRow(_ label: String?, _ controls: [NSView], trailing: NSView? = nil) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.addArrangedSubview(formLabel(label ?? ""))
        for c in controls { row.addArrangedSubview(c) }
        if let trailing {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            row.addArrangedSubview(spacer)
            row.addArrangedSubview(trailing)
        }
        row.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return row
    }

    private func currentPresetIndex() -> Int {
        if settings.engine == .onDevice { return 0 }
        if settings.engine == .openAICompatible {
            let base = settings.baseURL
            if base.contains("groq.com") { return 2 }
            if base.contains("openrouter.ai") { return 3 }
            return 1
        }
        return settings.engine == .anthropic ? 4 : 5
    }

    func addViews(to stack: NSStackView, header: NSTextField) {
        stack.addArrangedSubview(header)
        let note = NSTextField(wrappingLabelWithString: "Select text in any app and press the shortcut to replace it with its translation. Text that is not editable is shown in a card instead; hold ⌥ with the shortcut to always show the card. The direction is detected automatically, and line breaks, bullets and indentation are kept.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = NordTheme.secondaryText
        stack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        for popup in [languageA, languageB] {
            popup.addItems(withTitles: TranslationLanguage.all.map(\.name))
            popup.target = self
            popup.action = #selector(changed)
            popup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        }
        languageA.selectItem(at: TranslationLanguage.all.firstIndex { $0.code == settings.languageA } ?? 0)
        languageB.selectItem(at: TranslationLanguage.all.firstIndex { $0.code == settings.languageB } ?? 1)
        stack.addArrangedSubview(formRow("Languages:", [languageA, label("↔"), languageB]))

        stack.addArrangedSubview(formRow("Translate selection:", [recorder]))
        recorder.onKeyRecorded = { [weak self] key, modifiers in self?.record(key: key, modifiers: modifiers) }
        recorder.onClear = { [weak self] in
            guard let self else { return }
            self.settings.shortcut.enabled = false
            self.recorder.shortcut = self.settings.shortcut
            self.persist()
        }
        warning.textColor = NordTheme.amber
        warning.font = NSFont.systemFont(ofSize: 11)
        warning.isHidden = true
        warningRow = formRow(nil, [warning])
        warningRow.isHidden = true
        stack.addArrangedSubview(warningRow)

        presetPopup.addItems(withTitles: Self.presets.map(\.title))
        presetPopup.selectItem(at: currentPresetIndex())
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)
        presetPopup.widthAnchor.constraint(equalToConstant: 180).isActive = true
        stack.addArrangedSubview(formRow("Engine:", [presetPopup]))

        providerRows.orientation = .vertical
        providerRows.alignment = .leading
        providerRows.spacing = 10
        for field in [baseURLField, modelField, keyField] {
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: field === keyField ? 190 : controlWidth).isActive = true
        }
        baseURLField.stringValue = settings.baseURL
        modelField.stringValue = settings.model
        baseURLRow.setViews([formRow("Base URL:", [baseURLField])], in: .leading)
        baseURLRow.orientation = .vertical
        baseURLRow.alignment = .leading
        providerRows.addArrangedSubview(baseURLRow)
        modelField.placeholderString = "model"
        providerRows.addArrangedSubview(formRow("Model:", [modelField]))
        keyField.placeholderString = "Stored in Keychain"
        let saveKey = NSButton(title: "Save Key", target: self, action: #selector(saveKey))
        testButton.target = self
        testButton.action = #selector(testProvider)
        providerRows.addArrangedSubview(formRow("API key:", [keyField, saveKey, testButton]))
        keyStatus.font = NSFont.systemFont(ofSize: 11)
        keyStatus.textColor = NordTheme.secondaryText
        providerRows.addArrangedSubview(formRow(nil, [keyStatus]))
        stack.addArrangedSubview(providerRows)

        let privacy = NSTextField(wrappingLabelWithString: "Apple On-Device keeps text on this Mac. An AI provider receives the selected text; if it fails or takes longer than 8 seconds, Clipdeck falls back to on-device translation.")
        privacy.font = NSFont.systemFont(ofSize: 11)
        privacy.textColor = NordTheme.secondaryText
        privacy.maximumNumberOfLines = 0
        stack.addArrangedSubview(privacy)
        privacy.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        privacyNote = privacy
        refreshProviderVisibility()
    }

    var recorderControl: ShortcutRecorderControl { recorder }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.textColor = NordTheme.secondaryText
        return l
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 8
        r.widthAnchor.constraint(equalToConstant: 492).isActive = true
        return r
    }

    private func refreshProviderVisibility() {
        providerRows.isHidden = settings.engine == .onDevice
        baseURLRow.isHidden = settings.engine != .openAICompatible
        let preset = Self.presets[currentPresetIndex()]
        modelField.placeholderString = preset.model.isEmpty ? settings.engine.defaultModel : preset.model
        modelField.placeholderString = settings.engine.defaultModel
        if settings.engine != .onDevice {
            let stored = TranslationKeychain.read(settings.engine) != nil
            keyStatus.stringValue = stored ? "An API key is saved in the Keychain." : "No API key saved."
            keyStatus.textColor = stored ? NordTheme.sage : NordTheme.secondaryText
        }
    }

    private func persist() {
        settings.save()
        onShortcutChanged()
    }

    @objc private func changed() {
        settings.languageA = TranslationLanguage.all[max(0, languageA.indexOfSelectedItem)].code
        settings.languageB = TranslationLanguage.all[max(0, languageB.indexOfSelectedItem)].code
        settings.baseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespaces)
        settings.model = modelField.stringValue.trimmingCharacters(in: .whitespaces)
        if settings.languageA == settings.languageB {
            warning.stringValue = "Choose two different languages"; warning.isHidden = false; warningRow.isHidden = false
        } else if warning.stringValue == "Choose two different languages" {
            warning.stringValue = ""; warning.isHidden = true; warningRow.isHidden = true
        }
        persist()
    }

    @objc private func presetChanged() {
        let preset = Self.presets[max(0, min(presetPopup.indexOfSelectedItem, Self.presets.count - 1))]
        settings.engine = preset.engine
        settings.baseURL = preset.baseURL
        settings.model = ""
        baseURLField.stringValue = preset.baseURL
        modelField.stringValue = ""
        modelField.placeholderString = preset.model.isEmpty ? "model" : preset.model
        keyField.stringValue = ""
        testTask?.cancel()
        testButton.isEnabled = true
        refreshProviderVisibility()
        persist()
    }

    /// Checks the key with one tiny request and shows the result inline. Never throws or crashes.
    @objc private func testProvider() {
        let engine = settings.engine
        guard engine != .onDevice else { return }
        let typed = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty ? (TranslationKeychain.read(engine) ?? "") : typed
        let base = baseURLField.stringValue.trimmingCharacters(in: .whitespaces)
        let local = ["localhost", "127.0.0.1", "::1"].contains(URL(string: base.isEmpty ? engine.defaultBaseURL : base)?.host ?? "")
        guard !key.isEmpty || local else {
            keyStatus.stringValue = TranslationProviderCheck.missingKey
            keyStatus.textColor = NordTheme.amber
            return
        }
        let model = modelField.stringValue.trimmingCharacters(in: .whitespaces)
        let remote = RemoteTranslator(engine: engine, baseURL: base.isEmpty ? engine.defaultBaseURL : base, model: model.isEmpty ? engine.defaultModel : model, apiKey: key)
        testTask?.cancel()
        testButton.isEnabled = false
        keyStatus.stringValue = "Testing…"
        keyStatus.textColor = NordTheme.secondaryText
        testTask = Task { @MainActor [weak self] in
            var message: String
            var ok = false
            do {
                let result = try await remote.translate(["Hello"], from: "en", to: "zh-Hant")
                ok = result.count == 1
                message = ok ? TranslationProviderCheck.success : TranslationProviderCheck.message(for: TranslationProviderError.countMismatch)
            } catch {
                message = TranslationProviderCheck.message(for: error)
            }
            guard let self, !Task.isCancelled, self.settings.engine == engine else { return }
            self.testButton.isEnabled = true
            self.keyStatus.stringValue = message
            self.keyStatus.textColor = ok ? NordTheme.sage : NordTheme.amber
        }
    }

    @objc private func saveKey() {
        let ok = TranslationKeychain.write(keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), for: settings.engine)
        keyField.stringValue = ""
        refreshProviderVisibility()
        if !ok { keyStatus.stringValue = "Could not save the API key to the Keychain."; keyStatus.textColor = NordTheme.amber }
    }

    func controlTextDidEndEditing(_ obj: Notification) { changed() }

    private func record(key: UInt32, modifiers: UInt32) {
        switch TranslationShortcut.validate(keyCode: key, modifiers: modifiers, screenshots: ClipdeckSettings.load().screenshot) {
        case .valid(let shortcut):
            settings.shortcut = shortcut
            recorder.shortcut = shortcut
            warning.stringValue = ""
            warning.isHidden = true
            warningRow.isHidden = true
            persist()
        case .invalid(let reason): warning.stringValue = reason; warning.isHidden = false; warningRow.isHidden = false
        case .conflict(let name): warning.stringValue = "Conflicts with \(name)"; warning.isHidden = false; warningRow.isHidden = false
        }
    }
}

extension TranslationSettingsSection {
    /// Review only: shows the provider rows for the given engine without saving anything.
    func previewProviderRows(engine: TranslationEngine) {
        settings.engine = engine
        presetPopup.selectItem(at: currentPresetIndex())
        baseURLField.stringValue = settings.baseURL.isEmpty && engine == .openAICompatible ? engine.defaultBaseURL : settings.baseURL
        refreshProviderVisibility()
    }
}
