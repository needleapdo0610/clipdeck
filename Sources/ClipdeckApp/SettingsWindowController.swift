import AppKit
import ClipdeckCore
import ServiceManagement

public final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private var settings: ClipdeckSettings
    private let onSettingsChanged: (ClipdeckSettings) -> Void

    private let limitPopup = NSPopUpButton()
    private let maskToggle = NSButton(checkboxWithTitle: "Mask API keys & Bearer tokens in card previews", target: nil, action: nil)
    private let plainToggle = NSButton(checkboxWithTitle: "Paste as plain text by default", target: nil, action: nil)
    private let loginToggle = NSButton(checkboxWithTitle: "Launch Clipdeck at login", target: nil, action: nil)
    private let ignoredAppsField = NSTextView()
    private var captureToggles: [NSButton] = []
    private var recorders: [ShortcutRecorderControl] = []
    private let shortcutWarning = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "")
    private let templateField = NSTextField()
    private let templatePreview = NSTextField(labelWithString: "")
    private let axStatusLabel = NSTextField(labelWithString: "")
    private let translationSection = TranslationSettingsSection { HotkeyManager.shared.updateTranslationHotkey() }

    public init(settings: ClipdeckSettings, onSettingsChanged: @escaping (ClipdeckSettings) -> Void) {
        self.settings = settings
        self.onSettingsChanged = onSettingsChanged

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 760),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Clipdeck Settings"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = false
        window.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.075, blue: 0.10, alpha: 0.96)
        window.center()

        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: Layout helpers

    static let contentWidth: CGFloat = 492
    static let labelWidth: CGFloat = 150
    static let controlWidth: CGFloat = 250

    private func formLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.textColor = NordTheme.primaryText
        l.font = NSFont.systemFont(ofSize: 13)
        l.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
        return l
    }

    /// One form row: right-aligned label column, then controls on a common leading edge.
    private func formRow(_ label: String?, _ controls: [NSView], trailing: NSView? = nil) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.addArrangedSubview(label.map(formLabel) ?? NSView())
        if label == nil { row.views[0].widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true }
        for c in controls { row.addArrangedSubview(c) }
        if let trailing {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            row.addArrangedSubview(spacer)
            row.addArrangedSubview(trailing)
        }
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return row
    }

    /// Full-width content indented to the control column.
    private func indented(_ view: NSView) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        let pad = NSView()
        pad.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
        row.addArrangedSubview(pad)
        row.addArrangedSubview(view)
        view.widthAnchor.constraint(equalToConstant: Self.contentWidth - Self.labelWidth - 10).isActive = true
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return row
    }

    private func fullWidth(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return view
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 36, left: 24, bottom: 22, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let settingsScroll = NSScrollView()
        settingsScroll.drawsBackground = false
        settingsScroll.hasVerticalScroller = true
        settingsScroll.autohidesScrollers = false
        settingsScroll.scrollerStyle = .legacy
        settingsScroll.verticalScroller = CapsuleScroller()
        settingsScroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(settingsScroll); settingsScroll.documentView = stack
        NSLayoutConstraint.activate([
            settingsScroll.topAnchor.constraint(equalTo: content.topAnchor), settingsScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            settingsScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), settingsScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: settingsScroll.contentView.widthAnchor)
        ])
        self.stack = stack

        func section(_ title: String, first: Bool = false) {
            let h = sectionHeader(title)
            stack.addArrangedSubview(h)
            if !first, stack.arrangedSubviews.count >= 2 { stack.setCustomSpacing(26, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2]) }
            stack.setCustomSpacing(10, after: h)
        }

        // General
        section("GENERAL", first: true)
        let choices = [100, 250, 500, 1000, 2500]
        limitPopup.addItems(withTitles: choices.map { "\($0) clips" })
        limitPopup.selectItem(at: choices.firstIndex(of: settings.historyLimit) ?? 2)
        limitPopup.target = self
        limitPopup.action = #selector(saveChanges)
        limitPopup.widthAnchor.constraint(equalToConstant: 120).isActive = true
        stack.addArrangedSubview(formRow("Unpinned history limit:", [limitPopup]))
        for toggle in [maskToggle, plainToggle, loginToggle] {
            toggle.target = self
            toggle.action = #selector(saveChanges)
            stack.addArrangedSubview(formRow(nil, [toggle]))
        }
        maskToggle.state = settings.maskSecretsInPreview ? .on : .off
        plainToggle.state = settings.pastePlainTextByDefault ? .on : .off
        loginToggle.state = settings.launchAtLogin ? .on : .off
        let hotkeyLbl = NSTextField(labelWithString: "Global shortcut:  ⇧⌘V  toggles the Clipdeck drawer")
        hotkeyLbl.font = NSFont.systemFont(ofSize: 11)
        hotkeyLbl.textColor = NordTheme.secondaryText
        stack.addArrangedSubview(formRow(nil, [hotkeyLbl]))

        // Screenshots
        section("SCREENSHOTS & OCR")
        for action in CaptureShortcutAction.allCases {
            let toggle = NSButton(checkboxWithTitle: "Enabled", target: self, action: #selector(saveChanges))
            toggle.state = settings.screenshot[action].enabled ? .on : .off; captureToggles.append(toggle)
            let recorder = ShortcutRecorderControl(shortcut: settings.screenshot[action]); recorders.append(recorder)
            stack.addArrangedSubview(formRow(action.title, [recorder], trailing: toggle))
            recorder.onRecordingStateChanged = { [weak self, weak recorder] recording in
                guard let self else { return }
                if recording { self.recorders.filter { $0 !== recorder }.forEach { $0.stopRecording() }; self.translationSection.recorderControl.stopRecording() }
                HotkeyManager.shared.setSuspended(self.recorders.contains(where: \.isRecording) || self.translationSection.recorderControl.isRecording)
            }
            recorder.onKeyRecorded = { [weak self] key, modifiers in self?.record(key: key, modifiers: modifiers, action: action) }
            recorder.onClear = { [weak self] in guard let self else { return }; self.settings.screenshot[action].enabled = false; self.refreshShortcuts(); self.persistShortcuts() }
        }
        shortcutWarning.textColor = NordTheme.amber; shortcutWarning.font = NSFont.systemFont(ofSize: 11)
        shortcutWarning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(formRow(nil, [shortcutWarning], trailing: NSButton(title: "Reset Defaults", target: self, action: #selector(resetShortcuts))))

        folderLabel.stringValue = settings.screenshot.saveFolderPath.isEmpty ? "Ask where to save" : settings.screenshot.saveFolderPath
        folderLabel.lineBreakMode = .byTruncatingMiddle; folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderLabel.textColor = NordTheme.secondaryText
        folderLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        stack.addArrangedSubview(formRow("Save folder:", [folderLabel, NSButton(title: "Choose…", target: self, action: #selector(chooseFolder)), NSButton(title: "Clear", target: self, action: #selector(clearFolder))]))

        templateField.stringValue = settings.screenshot.filenameTemplate; templateField.delegate = self
        templateField.widthAnchor.constraint(equalToConstant: Self.controlWidth).isActive = true
        stack.addArrangedSubview(formRow("Filename template:", [templateField]))
        templatePreview.font = NordTheme.monoFont(size: 10.5); templatePreview.textColor = NordTheme.secondaryText
        templatePreview.lineBreakMode = .byTruncatingMiddle
        stack.addArrangedSubview(formRow(nil, [templatePreview]))
        updateTemplatePreview()

        // Translation
        translationSection.labelColumnWidth = Self.labelWidth
        translationSection.contentWidth = Self.contentWidth
        translationSection.controlWidth = Self.controlWidth
        translationSection.addViews(to: stack, header: sectionHeader("TRANSLATION"))
        if let h = stack.arrangedSubviews.dropLast().last { stack.setCustomSpacing(26, after: h) }
        translationSection.recorderControl.onRecordingStateChanged = { [weak self] recording in
            guard let self else { return }
            if recording { self.recorders.forEach { $0.stopRecording() } }
            HotkeyManager.shared.setSuspended(self.translationSection.recorderControl.isRecording || self.recorders.contains(where: \.isRecording))
        }

        // Accessibility
        section("ACCESSIBILITY")
        axStatusLabel.font = NordTheme.sansFont(size: 12, weight: .semibold)
        axStatusLabel.maximumNumberOfLines = 2
        axStatusLabel.lineBreakMode = .byWordWrapping
        axStatusLabel.cell?.wraps = true
        let axHelp = NSTextField(wrappingLabelWithString: "Needed to send ⌘V automatically when you pick a clip. Open System Settings → Privacy & Security → Accessibility (or \"Override System and App Protection\" on newer macOS) and enable Clipdeck.")
        axHelp.font = NordTheme.sansFont(size: 11)
        axHelp.textColor = NordTheme.secondaryText
        axHelp.maximumNumberOfLines = 0
        let axBtn = NSButton(title: "Open Accessibility Settings", target: self, action: #selector(openAccessibility))
        stack.addArrangedSubview(fullWidth(axStatusLabel))
        stack.addArrangedSubview(fullWidth(axHelp))
        stack.addArrangedSubview(axBtn)
        refreshAccessibilityStatus()
        window?.delegate = self

        // Privacy
        section("PRIVACY · IGNORED BUNDLE IDS (ONE PER LINE)")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .legacy
        scroll.verticalScroller = CapsuleScroller()
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.white.withAlphaComponent(0.04)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        ignoredAppsField.font = NordTheme.monoFont(size: 11)
        ignoredAppsField.string = settings.ignoredBundleIDs.joined(separator: "\n")
        ignoredAppsField.isVerticallyResizable = true
        ignoredAppsField.isHorizontallyResizable = false
        ignoredAppsField.autoresizingMask = [.width]
        ignoredAppsField.textContainer?.widthTracksTextView = true
        ignoredAppsField.drawsBackground = false
        ignoredAppsField.textContainerInset = NSSize(width: 6, height: 6)
        scroll.documentView = ignoredAppsField
        stack.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            scroll.heightAnchor.constraint(equalToConstant: 96)
        ])
        let savePrivacy = NSButton(title: "Save Privacy List", target: self, action: #selector(saveChanges))
        stack.addArrangedSubview(savePrivacy)

        // MCP
        section("LOCAL MCP SERVER (CLAUDE CODE / CODEX)")
        let mcpSnippet = """
        { "mcpServers": { "clipdeck": { "command": "/Applications/Clipdeck.app/Contents/MacOS/clipdeck-mcp" } } }
        """
        let mcpBox = NSTextField(wrappingLabelWithString: mcpSnippet)
        mcpBox.font = NordTheme.monoFont(size: 10.5)
        mcpBox.textColor = NordTheme.secondaryText
        mcpBox.isSelectable = true
        mcpBox.maximumNumberOfLines = 0
        stack.addArrangedSubview(fullWidth(mcpBox))
        stack.addArrangedSubview(NSButton(title: "Copy MCP Config", target: self, action: #selector(copyMCPConfig)))
    }

    private var stack: NSStackView?

    private func sectionHeader(_ title: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: "")
        lbl.attributedStringValue = NordTheme.trackedMicroLabel(title, color: NordTheme.frostCyan, size: 10)
        return lbl
    }

    @objc private func saveChanges() {
        let choices = [100, 250, 500, 1000, 2500]
        let idx = max(0, min(limitPopup.indexOfSelectedItem, choices.count - 1))
        settings.historyLimit = choices[idx]
        settings.maskSecretsInPreview = (maskToggle.state == .on)
        settings.pastePlainTextByDefault = (plainToggle.state == .on)
        settings.launchAtLogin = (loginToggle.state == .on)
        if captureToggles.count == 4 {
            settings.screenshot.regionCapture.enabled = captureToggles[0].state == .on
            settings.screenshot.windowCapture.enabled = captureToggles[1].state == .on
            settings.screenshot.scrollingCapture.enabled = captureToggles[2].state == .on
            settings.screenshot.ocrCapture.enabled = captureToggles[3].state == .on
        }
        for (index, action) in CaptureShortcutAction.allCases.enumerated() { recorders[index].shortcut = settings.screenshot[action] }
        settings.screenshot.filenameTemplate = templateField.stringValue
        settings.ignoredBundleIDs = ignoredAppsField.string
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if settings.launchAtLogin {
            try? SMAppService.mainApp.register()
        } else {
            try? SMAppService.mainApp.unregister()
        }

        settings.save()
        onSettingsChanged(settings)
    }

    public func controlTextDidChange(_ obj: Notification) { updateTemplatePreview(); saveChanges() }
    private func updateTemplatePreview() { templatePreview.stringValue = "Preview: " + FilenameTemplateFormatter.format(template: templateField.stringValue, date: Date()) }
    @objc private func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] result in guard result == .OK, let self, let url = panel.url else { return }; self.settings.screenshot.saveFolderPath = url.path; self.folderLabel.stringValue = url.path; self.saveChanges() }
    }
    @objc private func clearFolder() { settings.screenshot.saveFolderPath = ""; folderLabel.stringValue = "Ask where to save"; saveChanges() }
    private func refreshAccessibilityStatus() {
        let trusted = AXIsProcessTrusted()
        axStatusLabel.stringValue = trusted
            ? "Accessibility (Auto-Paste): Granted"
            : "Accessibility (Auto-Paste): Not granted"
        axStatusLabel.textColor = trusted ? NordTheme.sage : NordTheme.amber
    }

    private func refreshShortcuts() {
        for (index, action) in CaptureShortcutAction.allCases.enumerated() { let shortcut = settings.screenshot[action]; captureToggles[index].state = shortcut.enabled ? .on : .off; recorders[index].shortcut = shortcut }
    }
    private func persistShortcuts() { settings.save(); onSettingsChanged(settings) }
    private func record(key: UInt32, modifiers: UInt32, action: CaptureShortcutAction) {
        switch CaptureShortcutValidator.validate(keyCode: key, modifiers: modifiers, for: action, in: settings.screenshot) {
        case .valid(let shortcut): settings.screenshot[action] = shortcut; shortcutWarning.stringValue = ""; refreshShortcuts(); persistShortcuts()
        case .invalid(let reason): shortcutWarning.stringValue = reason
        case .conflict(let name): shortcutWarning.stringValue = "Conflicts with \(name)"
        }
    }
    @objc private func resetShortcuts() { settings.screenshot.resetShortcutsToDefaults(); shortcutWarning.stringValue = ""; refreshShortcuts(); persistShortcuts() }
    public func windowWillClose(_ notification: Notification) { recorders.forEach { $0.stopRecording() }; translationSection.recorderControl.stopRecording() }
    public func windowDidResignKey(_ notification: Notification) { recorders.forEach { $0.stopRecording() }; translationSection.recorderControl.stopRecording() }

    public func windowDidBecomeKey(_ notification: Notification) {
        refreshAccessibilityStatus()
    }

    @objc private func openAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshAccessibilityStatus()
    }

    @objc private func copyMCPConfig() {
        let snippet = """
        {
          "mcpServers": {
            "clipdeck": {
              "command": "/Applications/Clipdeck.app/Contents/MacOS/clipdeck-mcp"
            }
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
    }
}

extension SettingsWindowController {
    /// Review only: renders the settings window content offscreen.
    func renderForReview(dark: Bool, showProvider: Bool) -> NSBitmapImageRep? {
        guard let window, let view = window.contentView else { return nil }
        // The settings window is dark-only; always render its real appearance.
        window.appearance = NSAppearance(named: .darkAqua)
        if showProvider { translationSection.previewProviderRows(engine: .openAICompatible) }
        if let stack, let scroll = stack.enclosingScrollView {
            stack.layoutSubtreeIfNeeded()
            let fit = stack.fittingSize.height
            window.setContentSize(NSSize(width: window.frame.width, height: ceil(fit)))
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        view.layoutSubtreeIfNeeded()
        let pdf = view.dataWithPDF(inside: view.bounds)
        guard let image = NSImage(data: pdf) else { return nil }
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor(calibratedRed: 0.06, green: 0.075, blue: 0.10, alpha: 1) : NSColor(calibratedWhite: 0.96, alpha: 1)).setFill()
        view.bounds.fill()
        image.draw(in: view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
