import AppKit
import ClipdeckCore

/// Short first-run setup & permission guidance window (#7).
public final class OnboardingWindowController: NSWindowController {
    private let onComplete: (CaptureShortcut, RetentionPolicy) -> Void
    private var selectedShortcut: CaptureShortcut
    private var selectedRetention: RetentionPolicy
    private let retentionPopup = NSPopUpButton()
    private let axStatusLabel = NSTextField(labelWithString: "")
    private let clipStatusLabel = NSTextField(labelWithString: "")

    public init(
        currentShortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut,
        currentRetention: RetentionPolicy = .countLimit,
        onComplete: @escaping (CaptureShortcut, RetentionPolicy) -> Void
    ) {
        self.selectedShortcut = currentShortcut
        self.selectedRetention = currentRetention
        self.onComplete = onComplete

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Welcome to Clipdeck"
        win.center()

        super.init(window: win)
        buildUI(in: win)
        refreshPermissions()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(in window: NSWindow) {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: "Set up Clipdeck")
        heading.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        let sub = NSTextField(wrappingLabelWithString: "Choose your opening shortcut, history retention, and verify macOS permissions. You can reopen this setup anytime from Settings.")
        sub.font = NSFont.systemFont(ofSize: 12.5)
        sub.textColor = .secondaryLabelColor

        let shortcutRow = NSStackView()
        shortcutRow.orientation = .horizontal
        shortcutRow.spacing = 10
        let sLbl = NSTextField(labelWithString: "Opening shortcut:")
        sLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let recorder = ShortcutRecorderControl(shortcut: selectedShortcut)
        recorder.onKeyRecorded = { [weak self, weak recorder] key, modifiers in if case .valid(let next) = DrawerShortcutValidator.validate(keyCode: key, modifiers: modifiers, settings: ClipdeckSettings(), translation: TranslationSettings.load()) { self?.selectedShortcut = next; recorder?.shortcut = next } }
        shortcutRow.addArrangedSubview(sLbl)
        shortcutRow.addArrangedSubview(recorder)

        let retRow = NSStackView()
        retRow.orientation = .horizontal
        retRow.spacing = 10
        let rLbl = NSTextField(labelWithString: "Keep history:")
        rLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        for policy in RetentionPolicy.allCases {
            retentionPopup.addItem(withTitle: policy.title)
        }
        if let idx = RetentionPolicy.allCases.firstIndex(of: selectedRetention) {
            retentionPopup.selectItem(at: idx)
        }
        retentionPopup.target = self
        retentionPopup.action = #selector(retentionChanged)
        retRow.addArrangedSubview(rLbl)
        retRow.addArrangedSubview(retentionPopup)

        let permTitle = NSTextField(labelWithString: "Permissions")
        permTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)

        axStatusLabel.font = NSFont.systemFont(ofSize: 12)
        clipStatusLabel.font = NSFont.systemFont(ofSize: 12)

        let axBtn = NSButton(title: "Open Accessibility Settings…", target: self, action: #selector(openAccessibility))
        axBtn.bezelStyle = .rounded

        let btnBar = NSStackView()
        btnBar.orientation = .horizontal
        btnBar.spacing = 10
        let skipBtn = NSButton(title: "Skip for Now", target: self, action: #selector(handleSkip))
        skipBtn.bezelStyle = .rounded
        let doneBtn = NSButton(title: "Finish Setup", target: self, action: #selector(handleDone))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"
        btnBar.addArrangedSubview(skipBtn)
        btnBar.addArrangedSubview(doneBtn)

        root.addArrangedSubview(heading)
        root.addArrangedSubview(sub)
        root.addArrangedSubview(shortcutRow)
        root.addArrangedSubview(retRow)
        root.addArrangedSubview(permTitle)
        root.addArrangedSubview(clipStatusLabel)
        root.addArrangedSubview(axStatusLabel)
        root.addArrangedSubview(axBtn)
        root.addArrangedSubview(btnBar)

        let host = NSView()
        host.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: host.topAnchor),
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            root.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor)
        ])
        window.contentView = host
    }

    public func refreshPermissions() {
        let status = PermissionStatus(
            accessibilityGranted: AXIsProcessTrusted(),
            clipboardReadable: true
        )
        clipStatusLabel.stringValue = status.clipboardReadable ? "✓ Clipboard access ready" : "⚠ Clipboard access restricted"
        axStatusLabel.stringValue = status.accessibilityGranted
            ? "✓ Accessibility granted (direct paste enabled)"
            : "⚠ Accessibility not granted — \(status.accessibilityPaneLabel)"
    }

    @objc private func retentionChanged() {
        let idx = max(0, retentionPopup.indexOfSelectedItem)
        if idx < RetentionPolicy.allCases.count {
            selectedRetention = RetentionPolicy.allCases[idx]
        }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(PermissionStatus(accessibilityGranted: false, clipboardReadable: true).accessibilitySettingsURL)
    }

    @objc private func handleSkip() {
        UserDefaults.standard.set(true, forKey: OnboardingPolicy.completedKey)
        close()
    }

    @objc private func handleDone() {
        UserDefaults.standard.set(true, forKey: OnboardingPolicy.completedKey)
        onComplete(selectedShortcut, selectedRetention)
        close()
    }
}
