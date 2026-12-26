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
    private let folderLabel = NSTextField(labelWithString: "")
    private let templateField = NSTextField()
    private let templatePreview = NSTextField(labelWithString: "")
    private let axStatusLabel = NSTextField(labelWithString: "")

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

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 24, bottom: 22, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let settingsScroll = NSScrollView()
        settingsScroll.drawsBackground = false; settingsScroll.hasVerticalScroller = true
        settingsScroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(settingsScroll); settingsScroll.documentView = stack
        NSLayoutConstraint.activate([
            settingsScroll.topAnchor.constraint(equalTo: content.topAnchor), settingsScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            settingsScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), settingsScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: settingsScroll.contentView.widthAnchor)
        ])

        // General
        stack.addArrangedSubview(sectionHeader("GENERAL"))

        let limitRow = NSStackView()
        limitRow.orientation = .horizontal
        limitRow.spacing = 10
        let limitLbl = NSTextField(labelWithString: "Unpinned history limit:")
        limitLbl.textColor = NordTheme.primaryText
        let choices = [100, 250, 500, 1000, 2500]
        limitPopup.addItems(withTitles: choices.map { "\($0) clips" })
        if let idx = choices.firstIndex(of: settings.historyLimit) {
            limitPopup.selectItem(at: idx)
        } else {
            limitPopup.selectItem(at: 2)
        }
        limitPopup.target = self
        limitPopup.action = #selector(saveChanges)
        limitRow.addArrangedSubview(limitLbl)
        limitRow.addArrangedSubview(limitPopup)
        stack.addArrangedSubview(limitRow)

        let hotkeyLbl = NSTextField(labelWithString: "Global Shortcut:  ⇧⌘V  (Toggle Clipdeck drawer)")
        hotkeyLbl.font = NordTheme.monoFont(size: 11.5)
        hotkeyLbl.textColor = NordTheme.frostCyan
        stack.addArrangedSubview(hotkeyLbl)

        for toggle in [maskToggle, plainToggle, loginToggle] {
            toggle.target = self
            toggle.action = #selector(saveChanges)
            stack.addArrangedSubview(toggle)
        }
        maskToggle.state = settings.maskSecretsInPreview ? .on : .off
        plainToggle.state = settings.pastePlainTextByDefault ? .on : .off
        loginToggle.state = settings.launchAtLogin ? .on : .off

        stack.addArrangedSubview(sectionHeader("SCREENSHOTS & OCR"))
        for (name, shortcut) in [("Region Capture", settings.screenshot.regionCapture), ("Window Capture", settings.screenshot.windowCapture), ("Scrolling Capture", settings.screenshot.scrollingCapture), ("Quick OCR Capture", settings.screenshot.ocrCapture)] {
            let toggle = NSButton(checkboxWithTitle: "\(name)  \(shortcut.displayString)", target: self, action: #selector(saveChanges)); toggle.state = shortcut.enabled ? .on : .off; captureToggles.append(toggle); stack.addArrangedSubview(toggle)
        }
        let folderRow = NSStackView(); folderRow.orientation = .horizontal; folderRow.spacing = 8
        folderLabel.stringValue = settings.screenshot.saveFolderPath.isEmpty ? "Ask where to save" : settings.screenshot.saveFolderPath
        folderLabel.lineBreakMode = .byTruncatingMiddle; folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderRow.addArrangedSubview(NSTextField(labelWithString: "Save folder:")); folderRow.addArrangedSubview(folderLabel)
        folderRow.addArrangedSubview(NSButton(title: "Choose…", target: self, action: #selector(chooseFolder)))
        folderRow.addArrangedSubview(NSButton(title: "Clear", target: self, action: #selector(clearFolder)))
        stack.addArrangedSubview(folderRow); folderRow.widthAnchor.constraint(equalToConstant: 492).isActive = true
        let templateRow = NSStackView(); templateRow.orientation = .horizontal; templateRow.spacing = 8
        templateField.stringValue = settings.screenshot.filenameTemplate; templateField.delegate = self
        templateRow.addArrangedSubview(NSTextField(labelWithString: "Filename template:")); templateRow.addArrangedSubview(templateField)
        stack.addArrangedSubview(templateRow); templateRow.widthAnchor.constraint(equalToConstant: 492).isActive = true
        templatePreview.font = NordTheme.monoFont(size: 10); templatePreview.textColor = NordTheme.secondaryText; stack.addArrangedSubview(templatePreview); updateTemplatePreview()

        // Accessibility
        let axBlock = NSStackView()
        axBlock.orientation = .vertical
        axBlock.alignment = .leading
        axBlock.spacing = 6
        axStatusLabel.font = NordTheme.sansFont(size: 11.5, weight: .semibold)
        axStatusLabel.maximumNumberOfLines = 2
        axStatusLabel.lineBreakMode = .byWordWrapping
        axStatusLabel.cell?.wraps = true
        axStatusLabel.preferredMaxLayoutWidth = 492
        let axHelp = NSTextField(wrappingLabelWithString: "Needed to send ⌘V automatically when you pick a clip. Open System Settings → Privacy & Security → Accessibility (or \"Override System and App Protection\" on newer macOS) and enable Clipdeck.")
        axHelp.font = NordTheme.sansFont(size: 11)
        axHelp.textColor = NordTheme.secondaryText
        axHelp.maximumNumberOfLines = 0
        axHelp.preferredMaxLayoutWidth = 492
        let axBtn = NSButton(title: "Open Accessibility Settings", target: self, action: #selector(openAccessibility))
        axBlock.addArrangedSubview(axStatusLabel)
        axBlock.addArrangedSubview(axHelp)
        axBlock.addArrangedSubview(axBtn)
        stack.addArrangedSubview(axBlock)
        NSLayoutConstraint.activate([
            axBlock.widthAnchor.constraint(equalToConstant: 492),
            axStatusLabel.widthAnchor.constraint(equalToConstant: 492),
            axHelp.widthAnchor.constraint(equalToConstant: 492)
        ])
        refreshAccessibilityStatus()
        window?.delegate = self

        // Ignored Apps
        stack.addArrangedSubview(sectionHeader("PRIVACY · IGNORED BUNDLE IDS (ONE PER LINE)"))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        ignoredAppsField.font = NordTheme.monoFont(size: 11)
        ignoredAppsField.string = settings.ignoredBundleIDs.joined(separator: "\n")
        ignoredAppsField.autoresizingMask = [.width]
        scroll.documentView = ignoredAppsField
        stack.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 492),
            scroll.heightAnchor.constraint(equalToConstant: 82)
        ])

        // Local MCP Server snippet
        stack.addArrangedSubview(sectionHeader("LOCAL MCP SERVER (CLAUDE CODE / CODEX)"))
        let mcpSnippet = """
        { "mcpServers": { "clipdeck": { "command": "/Applications/Clipdeck.app/Contents/MacOS/clipdeck-mcp" } } }
        """
        let mcpBox = NSTextField(wrappingLabelWithString: mcpSnippet)
        mcpBox.font = NordTheme.monoFont(size: 10.5)
        mcpBox.textColor = NordTheme.secondaryText
        mcpBox.isSelectable = true
        stack.addArrangedSubview(mcpBox)

        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 10
        let copyBtn = NSButton(title: "Copy MCP Config", target: self, action: #selector(copyMCPConfig))
        let saveBtn = NSButton(title: "Save Privacy List", target: self, action: #selector(saveChanges))
        btnRow.addArrangedSubview(copyBtn)
        btnRow.addArrangedSubview(saveBtn)
        stack.addArrangedSubview(btnRow)
    }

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
