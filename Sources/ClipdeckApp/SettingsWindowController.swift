import AppKit
import ClipdeckCore
import ServiceManagement

public final class SettingsWindowController: NSWindowController {
    private var settings: ClipdeckSettings
    private let onSettingsChanged: (ClipdeckSettings) -> Void

    private let limitPopup = NSPopUpButton()
    private let maskToggle = NSButton(checkboxWithTitle: "Mask API keys & Bearer tokens in card previews", target: nil, action: nil)
    private let plainToggle = NSButton(checkboxWithTitle: "Paste as plain text by default", target: nil, action: nil)
    private let loginToggle = NSButton(checkboxWithTitle: "Launch Clipdeck at login", target: nil, action: nil)
    private let ignoredAppsField = NSTextView()
    private let axStatusLabel = NSTextField(labelWithString: "")

    public init(settings: ClipdeckSettings, onSettingsChanged: @escaping (ClipdeckSettings) -> Void) {
        self.settings = settings
        self.onSettingsChanged = onSettingsChanged

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 470),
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
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor)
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

        // Accessibility
        let axRow = NSStackView()
        axRow.orientation = .horizontal
        axRow.spacing = 10
        let trusted = AXIsProcessTrusted()
        axStatusLabel.stringValue = trusted
            ? "Accessibility: Granted (direct ⌘V paste active)"
            : "Accessibility: Not granted (copies to clipboard; grant for auto-paste)"
        axStatusLabel.font = NordTheme.sansFont(size: 11.5)
        axStatusLabel.textColor = trusted ? NordTheme.sage : NordTheme.amber
        let axBtn = NSButton(title: "Open Privacy Settings", target: self, action: #selector(openAccessibility))
        axRow.addArrangedSubview(axStatusLabel)
        axRow.addArrangedSubview(axBtn)
        stack.addArrangedSubview(axRow)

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

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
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
