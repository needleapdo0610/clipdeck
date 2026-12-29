import AppKit
import ClipdeckCore
import ServiceManagement

private final class SettingsFlippedDocView: NSView { override var isFlipped: Bool { true } }

public final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private var settings: ClipdeckSettings
    private let onSettingsChanged: (ClipdeckSettings) -> Void
    /// Number of unpinned clips a retention policy and count limit would delete now.
    public var pruningCountProvider: ((RetentionPolicy, Int) -> Int)?
    public var onExportBackup: (() -> Void)?
    public var onImportBackup: (() -> Void)?

    private let retentionPopup = NSPopUpButton()
    private var limitRow: NSView?
    private let limitPopup = NSPopUpButton()
    private let maskToggle = NSButton(checkboxWithTitle: "Mask API keys & Bearer tokens in card previews", target: nil, action: nil)
    private let confidentialToggle = NSButton(checkboxWithTitle: "Ignore confidential content (passwords, 1Password)", target: nil, action: nil)
    private let transientToggle = NSButton(checkboxWithTitle: "Ignore transient & auto-generated content", target: nil, action: nil)
    private let screenShareToggle = NSButton(checkboxWithTitle: "Hide Clipdeck windows during screen sharing", target: nil, action: nil)
    private let invalidBundleLabel = NSTextField(labelWithString: "")
    private let plainToggle = NSButton(checkboxWithTitle: "Paste as plain text by default", target: nil, action: nil)
    private let loginToggle = NSButton(checkboxWithTitle: "Launch Clipdeck at login", target: nil, action: nil)
    private let cycleToggle = NSButton(checkboxWithTitle: "Repeat opening shortcut to cycle pinboards", target: nil, action: nil)
    private let hideIconToggle = NSButton(checkboxWithTitle: "Hide menu bar icon", target: nil, action: nil)
    private let destinationPopup = NSPopUpButton()
    private let quickModifierPopup = NSPopUpButton()
    private let plainModifierPopup = NSPopUpButton()
    private lazy var drawerRecorder = ShortcutRecorderControl(shortcut: settings.drawerShortcut)
    private let generalWarning = NSTextField(labelWithString: "")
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
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Clipdeck Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = SettingsStyle.windowBackground
        window.contentMinSize = NSSize(width: 680, height: 480)
        window.minSize = NSSize(width: 680, height: 480)
        window.center()

        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: Layout

    private var axHelpRow: NSView?
    private var axButtonRow: NSView?
    private let privacyBox = SettingsTextBox()
    private let mcpBox = SettingsTextBox()
    private let mcpEnabledToggle = NSButton(checkboxWithTitle: "Enable local MCP server", target: nil, action: nil)
    private let mcpLegacyToggle = NSButton(checkboxWithTitle: "Allow legacy unauthenticated read-only clients (migration)", target: nil, action: nil)
    private let mcpClientsStack = NSStackView()
    private let mcpCredentialStore = KeychainMCPCredentialStore()
    private let autoUpdateToggle = NSButton(checkboxWithTitle: "Check GitHub releases daily for updates (opt-in)", target: nil, action: nil)

    private struct SidebarEntry {
        let id: String
        let title: String
        let symbol: String
        let color: NSColor
        let section: SettingsSectionView
    }
    private var sidebarEntries: [SidebarEntry] = []
    private var sidebarRows: [SettingsSidebarRowView] = []
    private let paneTitleLabel = NSTextField(labelWithString: "General")
    private var activeSectionID: String = "general"

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true

        // Left Liquid Glass sidebar (matching macOS 27 System Settings & Ledge)
        let sidebarGlass = GlassSurfaceView(cornerRadius: 0)
        sidebarGlass.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sidebarGlass)

        let appHeader = NSStackView()
        appHeader.orientation = .horizontal
        appHeader.alignment = .centerY
        appHeader.spacing = 10
        appHeader.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 32),
            iconView.heightAnchor.constraint(equalToConstant: 32),
        ])

        let titleCol = NSStackView()
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1
        let appTitle = NSTextField(labelWithString: "Clipdeck")
        appTitle.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        appTitle.textColor = NordTheme.primaryText
        let appSubtitle = NSTextField(labelWithString: "Settings")
        appSubtitle.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        appSubtitle.textColor = NordTheme.secondaryText
        titleCol.addArrangedSubview(appTitle)
        titleCol.addArrangedSubview(appSubtitle)
        appHeader.addArrangedSubview(iconView)
        appHeader.addArrangedSubview(titleCol)

        let sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 3
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false

        sidebarGlass.addSubview(appHeader)
        sidebarGlass.addSubview(sidebarStack)

        let divider = AdaptiveFillView(fill: NordTheme.hairline)
        divider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(divider)

        // Right solid HIG content pane
        let detailContainer = AdaptiveFillView(fill: SettingsStyle.windowBackground)
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(detailContainer)

        paneTitleLabel.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        paneTitleLabel.textColor = NordTheme.primaryText
        paneTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 28, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(paneTitleLabel)

        let settingsScroll = NSScrollView()
        settingsScroll.drawsBackground = false
        settingsScroll.hasVerticalScroller = true
        settingsScroll.autohidesScrollers = true
        settingsScroll.scrollerStyle = .overlay
        settingsScroll.translatesAutoresizingMaskIntoConstraints = false
        let docView = SettingsFlippedDocView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stack)
        detailContainer.addSubview(settingsScroll)
        settingsScroll.documentView = docView
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: docView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: docView.bottomAnchor),
            docView.widthAnchor.constraint(equalTo: settingsScroll.contentView.widthAnchor),
            docView.heightAnchor.constraint(greaterThanOrEqualTo: settingsScroll.contentView.heightAnchor),
        ])

        NSLayoutConstraint.activate([
            sidebarGlass.topAnchor.constraint(equalTo: content.topAnchor),
            sidebarGlass.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebarGlass.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebarGlass.widthAnchor.constraint(equalToConstant: 212),

            appHeader.topAnchor.constraint(equalTo: sidebarGlass.topAnchor, constant: 44),
            appHeader.leadingAnchor.constraint(equalTo: sidebarGlass.leadingAnchor, constant: 16),
            appHeader.trailingAnchor.constraint(lessThanOrEqualTo: sidebarGlass.trailingAnchor, constant: -16),

            sidebarStack.topAnchor.constraint(equalTo: appHeader.bottomAnchor, constant: 16),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebarGlass.leadingAnchor, constant: 10),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebarGlass.trailingAnchor, constant: -10),

            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebarGlass.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            detailContainer.topAnchor.constraint(equalTo: content.topAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            settingsScroll.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            settingsScroll.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            settingsScroll.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            settingsScroll.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),

        ])
        self.stack = stack

        let sectionMeta: [String: (id: String, symbol: String, color: NSColor)] = [
            "General": ("general", "gearshape.fill", NSColor.systemBlue),
            "Screenshots & OCR": ("screenshots", "camera.viewfinder", NSColor.systemTeal),
            "Translation": ("translation", "character.bubble.fill", NSColor.systemPurple),
            "Accessibility": ("accessibility", "accessibility", NSColor.systemGreen),
            "Privacy": ("privacy", "hand.raised.fill", NSColor.systemOrange),
            "Backup & Migration": ("backup", "externaldrive.fill.badge.timemachine", NSColor.systemIndigo),
            "Local MCP Server": ("mcp", "terminal.fill", NSColor.systemGray),
        ]

        func addSection(_ section: SettingsSectionView) {
            stack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
            let title = section.sectionTitle
            let meta = sectionMeta[title] ?? (title.lowercased(), "slider.horizontal.3", NSColor.systemBlue)
            sidebarEntries.append(SidebarEntry(id: meta.id, title: title, symbol: meta.symbol, color: meta.color, section: section))
            let row = SettingsSidebarRowView(id: meta.id, title: title, symbolName: meta.symbol, badgeColor: meta.color) { [weak self] id in
                self?.selectSection(id)
            }
            sidebarRows.append(row)
            sidebarStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor).isActive = true
        }

        // General
        let general = SettingsSectionView(title: "General")
        retentionPopup.addItems(withTitles: RetentionPolicy.allCases.map(\.title))
        retentionPopup.target = self
        retentionPopup.action = #selector(saveChanges)
        SettingsForm.fixedWidth(retentionPopup, 140)
        general.add(SettingsForm.row("Keep history:", [retentionPopup]))
        limitPopup.addItems(withTitles: Self.limitChoices.map { "\($0) clips" })
        limitPopup.target = self
        limitPopup.action = #selector(saveChanges)
        SettingsForm.fixedWidth(limitPopup, 140)
        let limitRow = SettingsForm.row("Unpinned history limit:", [limitPopup])
        self.limitRow = limitRow
        general.add(limitRow)
        destinationPopup.addItems(withTitles: PasteDestination.allCases.map(Self.title(for:)))
        destinationPopup.target = self
        destinationPopup.action = #selector(saveChanges)
        SettingsForm.fixedWidth(destinationPopup, 180)
        general.add(SettingsForm.row("When selecting a clip:", [destinationPopup]))
        for toggle in [maskToggle, plainToggle, loginToggle, cycleToggle] {
            toggle.target = self
            toggle.action = #selector(saveChanges)
            toggle.font = SettingsStyle.bodyFont
            general.add(SettingsForm.row(nil, [toggle]))
        }
        hideIconToggle.target = self
        hideIconToggle.action = #selector(hideIconChanged)
        hideIconToggle.font = SettingsStyle.bodyFont
        general.add(SettingsForm.row(nil, [hideIconToggle]))
        autoUpdateToggle.target = self; autoUpdateToggle.action = #selector(toggleAutoUpdates)
        autoUpdateToggle.state = settings.autoCheckUpdates ? .on : .off
        general.add(SettingsForm.row("Updates:", [autoUpdateToggle]))

        general.add(SettingsForm.row("Open Clipdeck:", [drawerRecorder]))
        drawerRecorder.onRecordingStateChanged = { [weak self] recording in self?.recordingChanged(recording, by: self?.drawerRecorder) }
        drawerRecorder.onKeyRecorded = { [weak self] key, modifiers in self?.recordDrawer(key: key, modifiers: modifiers) }
        drawerRecorder.onClear = { [weak self] in self?.clearDrawerShortcut() }
        quickModifierPopup.addItems(withTitles: QuickPasteModifier.allCases.map { "\($0.symbol) \($0.rawValue.capitalized)" })
        plainModifierPopup.addItems(withTitles: PlainTextModifier.allCases.map { "\($0.symbol) \($0.rawValue.capitalized)" })
        for popup in [quickModifierPopup, plainModifierPopup] {
            popup.target = self
            popup.action = #selector(modifiersChanged)
            SettingsForm.fixedWidth(popup, 140)
        }
        general.add(SettingsForm.row("Numbered paste:", [quickModifierPopup]))
        general.add(SettingsForm.row("Plain-text modifier:", [plainModifierPopup]))
        generalWarning.textColor = SettingsStyle.warning; generalWarning.font = SettingsStyle.helperFont
        generalWarning.lineBreakMode = .byTruncatingTail
        generalWarning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        general.add(SettingsForm.row(nil, [Self.glassButton("Reset", target: self, action: #selector(resetDrawerShortcuts)), generalWarning]))
        addSection(general)

        // Screenshots
        let shots = SettingsSectionView(title: "Screenshots & OCR")
        for action in CaptureShortcutAction.allCases {
            let toggle = NSButton(checkboxWithTitle: "Enabled", target: self, action: #selector(saveChanges))
            toggle.font = SettingsStyle.bodyFont
            toggle.state = settings.screenshot[action].enabled ? .on : .off; captureToggles.append(toggle)
            let recorder = ShortcutRecorderControl(shortcut: settings.screenshot[action]); recorders.append(recorder)
            shots.add(SettingsForm.row(action.title + ":", [recorder, toggle]))
            recorder.onRecordingStateChanged = { [weak self, weak recorder] recording in self?.recordingChanged(recording, by: recorder) }
            recorder.onKeyRecorded = { [weak self] key, modifiers in self?.record(key: key, modifiers: modifiers, action: action) }
            recorder.onClear = { [weak self] in guard let self else { return }; let previous = self.settings; self.settings.screenshot[action].enabled = false; self.refreshShortcuts(); self.persistShortcuts(previous: previous) }
        }
        shortcutWarning.textColor = SettingsStyle.warning; shortcutWarning.font = SettingsStyle.helperFont
        shortcutWarning.lineBreakMode = .byTruncatingTail
        shortcutWarning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shots.add(SettingsForm.row(nil, [Self.glassButton("Reset Defaults", target: self, action: #selector(resetShortcuts)), shortcutWarning]))

        folderLabel.stringValue = settings.screenshot.saveFolderPath.isEmpty ? "Ask where to save" : settings.screenshot.saveFolderPath
        folderLabel.lineBreakMode = .byTruncatingMiddle; folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderLabel.textColor = SettingsStyle.secondaryText
        folderLabel.font = SettingsStyle.bodyFont
        SettingsForm.fixedWidth(folderLabel, 120)
        shots.add(SettingsForm.row("Save folder:", [folderLabel, Self.glassButton("Choose…", target: self, action: #selector(chooseFolder)), Self.glassButton("Clear", target: self, action: #selector(clearFolder))]))

        templateField.stringValue = settings.screenshot.filenameTemplate; templateField.delegate = self
        SettingsForm.fixedWidth(templateField, SettingsStyle.controlWidth)
        shots.add(SettingsForm.row("Filename template:", [templateField]))
        templatePreview.font = SettingsStyle.helperFont; templatePreview.textColor = SettingsStyle.secondaryText
        templatePreview.lineBreakMode = .byTruncatingMiddle
        shots.add(SettingsForm.helperView(templatePreview))
        updateTemplatePreview()
        addSection(shots)

        // Translation
        let translation = SettingsSectionView(title: "Translation")
        translationSection.addViews(to: translation)
        translationSection.recorderControl.onRecordingStateChanged = { [weak self] recording in
            self?.recordingChanged(recording, by: self?.translationSection.recorderControl)
        }
        addSection(translation)
        refreshControls()

        // Accessibility
        let access = SettingsSectionView(title: "Accessibility")
        axStatusLabel.font = SettingsStyle.bodyFont
        axStatusLabel.maximumNumberOfLines = 2
        axStatusLabel.lineBreakMode = .byWordWrapping
        axStatusLabel.cell?.wraps = true
        access.add(SettingsForm.row("Auto-paste:", [axStatusLabel]))
        let axHelp = SettingsForm.helper("Needed to send ⌘V automatically when you pick a clip. Open System Settings → Privacy & Security → Accessibility (or \"Override System and App Protection\" on newer macOS) and enable Clipdeck.")
        axHelpRow = axHelp.row
        access.add(axHelp.row)
        let axButton = SettingsForm.row(nil, [Self.glassButton("Open Accessibility Settings", target: self, action: #selector(openAccessibility))])
        axButtonRow = axButton
        access.add(axButton)
        refreshAccessibilityStatus()
        window?.delegate = self
        addSection(access)

        // Privacy
        let privacy = SettingsSectionView(title: "Privacy")
        for toggle in [confidentialToggle, transientToggle, screenShareToggle] {
            toggle.target = self
            toggle.action = #selector(saveChanges)
            toggle.font = SettingsStyle.bodyFont
        }
        confidentialToggle.state = settings.ignoreConfidentialContent ? .on : .off
        transientToggle.state = settings.ignoreTransientContent ? .on : .off
        screenShareToggle.state = settings.hideDuringScreenSharing ? .on : .off
        privacy.add(SettingsForm.row("Capture:", [confidentialToggle]))
        privacy.add(SettingsForm.row("", [transientToggle]))
        privacy.add(SettingsForm.row("Screen sharing:", [screenShareToggle]))
        let ssNote = NSTextField(wrappingLabelWithString: "Hides Clipdeck windows from most screen-sharing and recording apps; hardware or legacy capture APIs may still show overlays."); ssNote.font = NSFont.systemFont(ofSize: 11); ssNote.textColor = SettingsStyle.secondaryText; privacy.add(SettingsForm.row("", [ssNote]))
        let pickAppBtn = NSButton(title: "Add App…", target: self, action: #selector(pickIgnoredApp))
        pickAppBtn.bezelStyle = NSButton.BezelStyle.rounded
        pickAppBtn.controlSize = NSControl.ControlSize.small
        privacy.add(SettingsForm.row("Ignored apps:", [pickAppBtn]))
        invalidBundleLabel.font = NSFont.systemFont(ofSize: 11)
        invalidBundleLabel.textColor = .systemOrange
        invalidBundleLabel.isHidden = true
        privacy.add(invalidBundleLabel)
        configureTextBox(privacyBox, scroll: true)
        ignoredAppsField.font = SettingsStyle.monoFont
        ignoredAppsField.textColor = SettingsStyle.primaryText
        ignoredAppsField.insertionPointColor = SettingsStyle.primaryText
        ignoredAppsField.string = settings.ignoredBundleIDs.joined(separator: "\n")
        ignoredAppsField.isVerticallyResizable = true
        ignoredAppsField.isHorizontallyResizable = false
        ignoredAppsField.autoresizingMask = [.width]
        ignoredAppsField.textContainer?.widthTracksTextView = true
        ignoredAppsField.drawsBackground = false
        ignoredAppsField.textContainerInset = NSSize(width: 8, height: 8)
        ignoredAppsField.alignment = .left
        if let scroll = privacyBox.subviews.first as? NSScrollView {
            scroll.documentView = ignoredAppsField
            ignoredAppsField.minSize = NSSize(width: 0, height: 0)
            ignoredAppsField.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            ignoredAppsField.frame = NSRect(origin: .zero, size: scroll.contentSize)
        }
        privacy.add(SettingsForm.controlBlock(privacyBox))
        privacyBox.heightAnchor.constraint(equalToConstant: 128).isActive = true
        privacy.add(SettingsForm.helper("Bundle IDs, one per line. Clips copied from these apps are not saved.").row)
        privacy.add(SettingsForm.row(nil, [Self.glassButton("Save Privacy List", target: self, action: #selector(saveChanges))]))
        addSection(privacy)

        // Backup
        let backup = SettingsSectionView(title: "Backup & Migration")
        backup.add(SettingsForm.row("Clipboard data:", [
            Self.glassButton("Export Backup…", target: self, action: #selector(exportBackup)),
            Self.glassButton("Import Backup…", target: self, action: #selector(importBackup))
        ]))
        backup.add(SettingsForm.helper("One file with your history, pinboards, titles and images, optionally password-protected. Importing adds clips and never replaces existing ones.").row)
        addSection(backup)

        // MCP
        let mcp = SettingsSectionView(title: "Local MCP Server")
        mcpEnabledToggle.target = self; mcpEnabledToggle.action = #selector(toggleMCPEnabled)
        mcpEnabledToggle.state = settings.mcp.enabled ? .on : .off
        mcpLegacyToggle.target = self; mcpLegacyToggle.action = #selector(toggleMCPLegacy)
        mcpLegacyToggle.state = settings.mcp.allowLegacyUnauthenticated ? .on : .off
        mcp.add(SettingsForm.row("Access:", [mcpEnabledToggle]))
        mcp.add(SettingsForm.row("", [mcpLegacyToggle]))
        mcp.add(SettingsForm.row("Clients:", [Self.glassButton("Add MCP Client…", target: self, action: #selector(addMCPClient))]))
        mcpClientsStack.orientation = .vertical
        mcpClientsStack.alignment = .leading
        mcpClientsStack.spacing = 4
        mcp.add(SettingsForm.controlBlock(mcpClientsStack))
        refreshMCPClientsUI()
        mcp.add(SettingsForm.row("Configuration:", []))
        configureTextBox(mcpBox, scroll: false)
        let mcpLabel = NSTextField(wrappingLabelWithString: Self.mcpDisplaySnippet)
        mcpLabel.font = SettingsStyle.monoFont
        mcpLabel.textColor = SettingsStyle.primaryText
        mcpLabel.isSelectable = true
        mcpLabel.maximumNumberOfLines = 0
        mcpLabel.translatesAutoresizingMaskIntoConstraints = false
        mcpBox.addSubview(mcpLabel)
        NSLayoutConstraint.activate([
            mcpLabel.leadingAnchor.constraint(equalTo: mcpBox.leadingAnchor, constant: 10),
            mcpLabel.trailingAnchor.constraint(equalTo: mcpBox.trailingAnchor, constant: -10),
            mcpLabel.topAnchor.constraint(equalTo: mcpBox.topAnchor, constant: 8),
            mcpLabel.bottomAnchor.constraint(equalTo: mcpBox.bottomAnchor, constant: -8),
        ])
        mcp.add(SettingsForm.controlBlock(mcpBox))
        mcp.add(SettingsForm.helper("Add this to the MCP settings of Claude Code or Codex.").row)
        mcp.add(SettingsForm.row(nil, [Self.glassButton("Copy MCP Config", target: self, action: #selector(copyMCPConfig))]))
        addSection(mcp)
        selectSection("general")
        scrollToTop()
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        scrollToTop()
    }

    public func selectSection(_ id: String) {
        let normalized: String
        switch id.lowercased() {
        case "bottom", "mcp": normalized = "mcp"
        case "shots", "ocr", "screenshots": normalized = "screenshots"
        case "access", "accessibility": normalized = "accessibility"
        case "translation", "translate": normalized = "translation"
        case "privacy": normalized = "privacy"
        case "backup": normalized = "backup"
        default: normalized = "general"
        }
        activeSectionID = normalized
        for entry in sidebarEntries {
            let active = entry.id == normalized
            entry.section.isHidden = !active
            if active {
                paneTitleLabel.stringValue = entry.title
            }
        }
        for row in sidebarRows {
            row.isSelected = (row.sectionID == normalized)
        }
        scrollToTop()
    }

#if DEBUG
    public func scrollToSection(_ name: String) {
        selectSection(name)
    }

#endif

    private func scrollToTop() {
        guard let stack, let scroll = stack.enclosingScrollView else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        let maxY = max(0, stack.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stack.isFlipped ? 0 : maxY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Standard push button with the public glass bezel; solid when Reduce Transparency is on.
    static func glassButton(_ title: String, target: AnyObject?, action: Selector) -> NSView {
        SettingsGlassButton(title: title, target: target, action: action)
    }

    static let mcpDisplaySnippet = "{\n  \"mcpServers\": {\n    \"clipdeck\": {\n      \"command\":\n        \"/Applications/Clipdeck.app/\"\n        \"/Contents/MacOS/clipdeck-mcp\"\n    }\n  }\n}"

    private func configureTextBox(_ box: SettingsTextBox, scroll: Bool) {
        box.wantsLayer = true
        box.translatesAutoresizingMaskIntoConstraints = false
        guard scroll else { return }
        let sv = NSScrollView()
        sv.drawsBackground = false
        sv.borderType = .noBorder
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .legacy
        sv.verticalScroller = SettingsScroller()
        sv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(sv)
        NSLayoutConstraint.activate([
            sv.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 2),
            sv.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -2),
            sv.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
            sv.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
        ])
    }

    private var stack: NSStackView?
    var renderScrollToBottom = false

    private static let limitChoices = [100, 250, 500, 1000, 2500]

    private static func title(for destination: PasteDestination) -> String {
        switch destination {
        case .directPaste: return "Paste to active app"
        case .copyOnly: return "Copy to clipboard"
        }
    }

    @objc private func saveChanges() {
        let previous = settings
        settings.retentionPolicy = RetentionPolicy.allCases[max(0, retentionPopup.indexOfSelectedItem)]
        let idx = max(0, min(limitPopup.indexOfSelectedItem, Self.limitChoices.count - 1))
        settings.historyLimit = Self.limitChoices[idx]
        let retentionChanged = settings.retentionPolicy != previous.retentionPolicy || settings.historyLimit != previous.historyLimit
        if retentionChanged && !confirmRetentionChange() {
            settings = previous
            refreshControls()
            return
        }
        limitRow?.isHidden = settings.retentionPolicy != .countLimit
        settings.pasteDestination = PasteDestination.allCases[max(0, destinationPopup.indexOfSelectedItem)]
        settings.maskSecretsInPreview = (maskToggle.state == .on)
        settings.ignoreConfidentialContent = (confidentialToggle.state == .on)
        settings.ignoreTransientContent = (transientToggle.state == .on)
        settings.hideDuringScreenSharing = (screenShareToggle.state == .on)
        settings.pastePlainTextByDefault = (plainToggle.state == .on)
        settings.launchAtLogin = (loginToggle.state == .on)
        settings.cyclePinboardsOnRepeatShortcut = (cycleToggle.state == .on)
        if captureToggles.count == 4 {
            settings.screenshot.regionCapture.enabled = captureToggles[0].state == .on
            settings.screenshot.windowCapture.enabled = captureToggles[1].state == .on
            settings.screenshot.scrollingCapture.enabled = captureToggles[2].state == .on
            settings.screenshot.ocrCapture.enabled = captureToggles[3].state == .on
        }
        for (index, action) in CaptureShortcutAction.allCases.enumerated() { recorders[index].shortcut = settings.screenshot[action] }
        settings.screenshot.filenameTemplate = templateField.stringValue
        let parsedBundles = BundleIDValidator.parse(ignoredAppsField.string)
        if parsedBundles.invalid.isEmpty {
            invalidBundleLabel.isHidden = true
            settings.ignoredBundleIDs = parsedBundles.valid
        } else {
            invalidBundleLabel.stringValue = "Invalid bundle IDs kept out of saved list: \(parsedBundles.invalid.joined(separator: ", "))"
            invalidBundleLabel.isHidden = false
            if !parsedBundles.valid.isEmpty { settings.ignoredBundleIDs = parsedBundles.valid }
        }

        guard commit(previous: previous) else { return }
        if settings.launchAtLogin != previous.launchAtLogin {
            if settings.launchAtLogin {
                try? SMAppService.mainApp.register()
            } else {
                try? SMAppService.mainApp.unregister()
            }
        }
    }

    /// Asks before a retention change that would delete clips right away. Returns false when cancelled.
    private func confirmRetentionChange() -> Bool {
        guard let count = pruningCountProvider?(settings.retentionPolicy, settings.historyLimit), count > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Shorten history retention?"
        alert.informativeText = "This will permanently delete \(count) unpinned \(count == 1 ? "clip" : "clips")."
        alert.addButton(withTitle: "Delete & Save").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func exportBackup() { onExportBackup?() }
    @objc private func importBackup() { onImportBackup?() }

    @objc private func pickIgnoredApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        var lines = BundleIDValidator.parse(ignoredAppsField.string).valid
        if !lines.contains(bundleID) { lines.append(bundleID) }
        ignoredAppsField.string = lines.joined(separator: "\n")
        saveChanges()
    }

    /// Saves settings; on failure restores `previous`, resets the controls and reports the error.
    @discardableResult
    private func commit(previous: ClipdeckSettings) -> Bool {
        guard settings.save() else {
            settings = previous
            refreshControls()
            generalWarning.stringValue = "Could not save settings. The previous value was restored."
            FloatingToast.show("Could not save settings")
            return false
        }
        onSettingsChanged(settings)
        return true
    }

    private func refreshControls() {
        retentionPopup.selectItem(at: RetentionPolicy.allCases.firstIndex(of: settings.retentionPolicy) ?? 0)
        limitPopup.selectItem(at: Self.limitChoices.firstIndex(of: settings.historyLimit) ?? 2)
        limitRow?.isHidden = settings.retentionPolicy != .countLimit
        destinationPopup.selectItem(at: PasteDestination.allCases.firstIndex(of: settings.pasteDestination) ?? 0)
        maskToggle.state = settings.maskSecretsInPreview ? .on : .off
        plainToggle.state = settings.pastePlainTextByDefault ? .on : .off
        loginToggle.state = settings.launchAtLogin ? .on : .off
        cycleToggle.state = settings.cyclePinboardsOnRepeatShortcut ? .on : .off
        hideIconToggle.state = settings.hideMenuBarIcon ? .on : .off
        drawerRecorder.shortcut = settings.drawerShortcut
        quickModifierPopup.selectItem(at: QuickPasteModifier.allCases.firstIndex(of: settings.quickPasteModifier) ?? 0)
        plainModifierPopup.selectItem(at: PlainTextModifier.allCases.firstIndex(of: settings.plainTextModifier) ?? 0)
        folderLabel.stringValue = settings.screenshot.saveFolderPath.isEmpty ? "Ask where to save" : settings.screenshot.saveFolderPath
        if templateField.stringValue != settings.screenshot.filenameTemplate { templateField.stringValue = settings.screenshot.filenameTemplate }
        refreshShortcuts()
    }

    private func recordingChanged(_ recording: Bool, by source: ShortcutRecorderControl?) {
        let all = recorders + [drawerRecorder, translationSection.recorderControl]
        if recording { all.filter { $0 !== source }.forEach { $0.stopRecording() } }
        HotkeyManager.shared.setSuspended(all.contains(where: \.isRecording))
    }

    // MARK: Opening shortcut, paste modifiers, menu bar icon

    private func recordDrawer(key: UInt32, modifiers: UInt32) {
        switch DrawerShortcutValidator.validate(keyCode: key, modifiers: modifiers, settings: settings, translation: TranslationSettings.load()) {
        case .valid(let shortcut):
            // The recorder resumes global hotkeys right after this callback; register once that has happened.
            DispatchQueue.main.async { [weak self] in self?.applyDrawerShortcut(shortcut) }
        case .invalid(let reason): generalWarning.stringValue = reason
        case .conflict(let name): generalWarning.stringValue = "Conflicts with \(name)"
        }
    }

    private func applyDrawerShortcut(_ shortcut: CaptureShortcut) {
        let previous = settings
        guard HotkeyManager.shared.updateDrawerHotkey(shortcut) else {
            HotkeyManager.shared.updateDrawerHotkey(previous.drawerShortcut)
            drawerRecorder.shortcut = previous.drawerShortcut
            generalWarning.stringValue = "Could not register \(shortcut.displayString). Another app may be using it."
            return
        }
        settings.drawerShortcut = shortcut
        drawerRecorder.shortcut = shortcut
        generalWarning.stringValue = ""
        if !commit(previous: previous) { HotkeyManager.shared.updateDrawerHotkey(previous.drawerShortcut) }
    }

    private func clearDrawerShortcut() {
        let previous = settings
        if let warning = settings.clearDrawerShortcut() { generalWarning.stringValue = warning; return }
        generalWarning.stringValue = ""
        drawerRecorder.shortcut = settings.drawerShortcut
        HotkeyManager.shared.updateDrawerHotkey(settings.drawerShortcut)
        if !commit(previous: previous) { HotkeyManager.shared.updateDrawerHotkey(previous.drawerShortcut) }
    }

    @objc private func resetDrawerShortcuts() {
        let previous = settings
        generalWarning.stringValue = settings.resetDrawerShortcuts(translation: TranslationSettings.load()) ?? ""
        if settings.drawerShortcut != previous.drawerShortcut, !HotkeyManager.shared.updateDrawerHotkey(settings.drawerShortcut) {
            settings.drawerShortcut = previous.drawerShortcut
            HotkeyManager.shared.updateDrawerHotkey(previous.drawerShortcut)
            generalWarning.stringValue = "Could not register ⇧⌘V. Another app may be using it."
        }
        refreshControls()
        if !commit(previous: previous) { HotkeyManager.shared.updateDrawerHotkey(previous.drawerShortcut) }
    }

    @objc private func modifiersChanged() {
        let quick = QuickPasteModifier.allCases[max(0, quickModifierPopup.indexOfSelectedItem)]
        let plain = PlainTextModifier.allCases[max(0, plainModifierPopup.indexOfSelectedItem)]
        guard !DrawerShortcutConfig.conflicts(quickPaste: quick, plainText: plain) else {
            refreshControls()
            generalWarning.stringValue = "Numbered paste and plain-text modifiers must differ."
            return
        }
        let previous = settings
        settings.quickPasteModifier = quick
        settings.plainTextModifier = plain
        generalWarning.stringValue = ""
        commit(previous: previous)
    }

    @objc private func hideIconChanged() {
        let previous = settings
        generalWarning.stringValue = settings.setHideMenuBarIcon(hideIconToggle.state == .on) ?? ""
        hideIconToggle.state = settings.hideMenuBarIcon ? .on : .off
        if settings != previous { commit(previous: previous) }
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
            ? "Granted"
            : "Not granted"
        axStatusLabel.textColor = trusted ? SettingsStyle.success : SettingsStyle.warning
        // Instructions and the button only matter while access is missing.
        axHelpRow?.isHidden = trusted
        axButtonRow?.isHidden = trusted
    }

    private func refreshShortcuts() {
        for (index, action) in CaptureShortcutAction.allCases.enumerated() { let shortcut = settings.screenshot[action]; captureToggles[index].state = shortcut.enabled ? .on : .off; recorders[index].shortcut = shortcut }
    }
    private func persistShortcuts(previous: ClipdeckSettings) {
        if !commit(previous: previous) { shortcutWarning.stringValue = "Could not save settings. The previous value was restored." }
    }
    private func record(key: UInt32, modifiers: UInt32, action: CaptureShortcutAction) {
        switch CaptureShortcutValidator.validate(keyCode: key, modifiers: modifiers, for: action, in: settings.screenshot, drawerShortcut: settings.drawerShortcut) {
        case .valid(let shortcut): let previous = settings; settings.screenshot[action] = shortcut; shortcutWarning.stringValue = ""; refreshShortcuts(); persistShortcuts(previous: previous)
        case .invalid(let reason): shortcutWarning.stringValue = reason
        case .conflict(let name): shortcutWarning.stringValue = "Conflicts with \(name)"
        }
    }
    @objc private func resetShortcuts() { let previous = settings; settings.screenshot.resetShortcutsToDefaults(); shortcutWarning.stringValue = ""; refreshShortcuts(); persistShortcuts(previous: previous) }
    private func stopAllRecorders() { (recorders + [drawerRecorder, translationSection.recorderControl]).forEach { $0.stopRecording() } }
    public func windowWillClose(_ notification: Notification) { stopAllRecorders() }
    public func windowDidResignKey(_ notification: Notification) { stopAllRecorders() }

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


    @objc private func toggleAutoUpdates() {
        settings.autoCheckUpdates = (autoUpdateToggle.state == .on)
        settings.save()
    }

    @objc private func toggleMCPEnabled() {
        settings.mcp.enabled = (mcpEnabledToggle.state == .on)
        settings.save()
    }

    @objc private func toggleMCPLegacy() {
        settings.mcp.allowLegacyUnauthenticated = (mcpLegacyToggle.state == .on)
        settings.save()
    }

    @objc private func addMCPClient() {
        let alert = NSAlert()
        alert.messageText = "New MCP Client"
        alert.informativeText = "Issue a per-client credential stored in Keychain."
        let nameField = NSTextField(frame: NSRect(x: 0, y: 28, width: 240, height: 22))
        nameField.placeholderString = "Client name (e.g. Claude Code)"
        let writeBox = NSButton(checkboxWithTitle: "Allow write tools (create pinboard / add item)", target: nil, action: nil)
        writeBox.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 54))
        acc.addSubview(nameField); acc.addSubview(writeBox)
        alert.accessoryView = acc
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let (rec, token) = try MCPAccessManager.issueClient(
                name: nameField.stringValue,
                allowWrite: writeBox.state == .on,
                settings: &settings.mcp,
                store: mcpCredentialStore
            )
            settings.save()
            let snippet = MCPAccessManager.clientConfigSnippet(binaryPath: "/Applications/Clipdeck.app/Contents/MacOS/clipdeck-mcp", token: token)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(snippet, forType: .string)
            refreshMCPClientsUI()
            let done = NSAlert()
            done.messageText = "Client '\(rec.name)' Created"
            done.informativeText = "The JSON config with its token has been copied to your clipboard."
            done.runModal()
        } catch {
            let err = NSAlert(error: error)
            err.runModal()
        }
    }

    @objc private func revokeMCPClient(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        MCPAccessManager.revokeClient(id: id, settings: &settings.mcp, store: mcpCredentialStore)
        settings.save()
        refreshMCPClientsUI()
    }

    private func refreshMCPClientsUI() {
        for v in mcpClientsStack.arrangedSubviews {
            mcpClientsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let active = settings.mcp.clients.filter { $0.isActive }
        if active.isEmpty {
            let empty = NSTextField(labelWithString: "No issued client tokens yet.")
            empty.font = SettingsStyle.helperFont
            empty.textColor = SettingsStyle.secondaryText
            mcpClientsStack.addArrangedSubview(empty)
            return
        }
        for client in active {
            let mode = client.allowWrite ? "read/write" : "read-only"
            let lbl = NSTextField(labelWithString: "• \(client.name) (\(mode))")
            lbl.font = SettingsStyle.bodyFont
            lbl.textColor = SettingsStyle.primaryText
            let btn = NSButton(title: "Revoke", target: self, action: #selector(revokeMCPClient(_:)))
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.identifier = NSUserInterfaceItemIdentifier(client.id)
            let row = NSStackView(views: [lbl, btn])
            row.orientation = .horizontal
            row.spacing = 8
            mcpClientsStack.addArrangedSubview(row)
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

extension SettingsWindowController {

    /// Review only: renders the settings window content offscreen at a given size.
    /// When bottom is true, scrolls to the end so the lower sections can be inspected.
    func renderForReview(dark: Bool, showProvider: Bool, size: NSSize? = nil, bottom: Bool = false, fullHeight: Bool = false) -> NSBitmapImageRep? {
        renderScrollToBottom = bottom
        guard let window, let view = window.contentView else { return nil }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if showProvider { translationSection.previewProviderRows(engine: .openAICompatible) }
        if let size { window.setContentSize(size) }
        if fullHeight, let stack {
            stack.layoutSubtreeIfNeeded()
            window.setContentSize(NSSize(width: window.frame.width, height: ceil(stack.fittingSize.height)))
        }
        view.layoutSubtreeIfNeeded()
        if let stack, let scroll = stack.enclosingScrollView {
            let maxY = max(0, stack.frame.height - scroll.contentView.bounds.height)
            let top = stack.isFlipped ? 0 : maxY
            scroll.contentView.scroll(to: NSPoint(x: 0, y: renderScrollToBottom ? (stack.isFlipped ? maxY : 0) : top))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        view.layoutSubtreeIfNeeded()
        view.needsDisplay = true
        guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: cached)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(cached)
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        window.appearance?.performAsCurrentDrawingAppearance {
            SettingsStyle.windowBackground.setFill()
            view.bounds.fill()
        }
        image.draw(in: view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
