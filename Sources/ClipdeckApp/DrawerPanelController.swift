import AppKit
import ClipdeckCore
import QuartzCore

private final class KeyableDrawerPanel: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

public final class DrawerPanelController: NSObject, NSTextFieldDelegate {
    private let store: DatabaseStore
    private let monitor: ClipboardMonitor
    private let settingsProvider: () -> ClipdeckSettings
    private let onOpenSettings: () -> Void

    private let panel: KeyableDrawerPanel
    private let glassView: GlassSurfaceView
    private let pinboardStack = NSStackView()
    private let filterStack = NSStackView()
    private let searchField = NSTextField()
    private let clearSearchBtn = CircularGlassButton(symbolName: "xmark", size: 18, iconPointSize: 8.5, tooltip: "Clear search")
    private let countLabel = NSTextField(labelWithString: "0")
    private let scrollView = HorizontalWheelScrollView()
    private let cardStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No clips match your filter.")

    private let previewController = QuickPreviewPanelController()
    private let transformController = TransformPopoverController()

    private var state = DrawerState()
    private var clips: [ClipItem] = []
    private var pinboards: [Pinboard] = []
    private var cardViews: [ClipCardView] = []
    private var previousApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isAnimatingOut = false

    public init(
        store: DatabaseStore,
        monitor: ClipboardMonitor,
        settingsProvider: @escaping () -> ClipdeckSettings,
        onOpenSettings: @escaping () -> Void
    ) {
        self.store = store
        self.monitor = monitor
        self.settingsProvider = settingsProvider
        self.onOpenSettings = onOpenSettings

        self.panel = KeyableDrawerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 306),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.glassView = GlassSurfaceView(cornerRadius: 20)
        super.init()

        configurePanel()
        buildUI()
        reloadData()
    }

    public var isVisible: Bool { state.isVisible && panel.isVisible }

    private func configurePanel() {
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false

        let host = FirstClickView(frame: panel.contentRect(forFrameRect: panel.frame))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        glassView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            glassView.topAnchor.constraint(equalTo: host.topAnchor),
            glassView.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        panel.contentView = host
        panel.onKeyEvent = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }
    }

    private func buildUI() {
        let root = glassView.contentContainer

        // Top Bar
        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false

        // Brand glyph
        let brandIcon = NSImageView()
        let brandCfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        brandIcon.image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "Clipdeck")?.withSymbolConfiguration(brandCfg)
        brandIcon.contentTintColor = NordTheme.frostCyan
        brandIcon.translatesAutoresizingMaskIntoConstraints = false

        // Floating frosted capsule container for Pinboard tabs (matching token-monitor DAY | MONTH | TOTAL)
        let pinCapsule = NSView()
        pinCapsule.wantsLayer = true
        pinCapsule.layer?.backgroundColor = NordTheme.pillContainerFill.cgColor
        pinCapsule.layer?.cornerRadius = 15
        pinCapsule.layer?.cornerCurve = .continuous
        pinCapsule.layer?.borderWidth = 1
        pinCapsule.layer?.borderColor = NordTheme.pillContainerBorder.cgColor
        pinCapsule.translatesAutoresizingMaskIntoConstraints = false

        pinboardStack.orientation = .horizontal
        pinboardStack.alignment = .centerY
        pinboardStack.spacing = 3
        pinboardStack.translatesAutoresizingMaskIntoConstraints = false
        pinCapsule.addSubview(pinboardStack)

        NSLayoutConstraint.activate([
            pinCapsule.heightAnchor.constraint(equalToConstant: 30),
            pinboardStack.leadingAnchor.constraint(equalTo: pinCapsule.leadingAnchor, constant: 3),
            pinboardStack.trailingAnchor.constraint(equalTo: pinCapsule.trailingAnchor, constant: -3),
            pinboardStack.centerYAnchor.constraint(equalTo: pinCapsule.centerYAnchor)
        ])

        // Search Pill
        let searchPill = NSView()
        searchPill.wantsLayer = true
        searchPill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        searchPill.layer?.cornerRadius = 15
        searchPill.layer?.cornerCurve = .continuous
        searchPill.layer?.borderWidth = 1
        searchPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        searchPill.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        let searchCfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?.withSymbolConfiguration(searchCfg)
        searchIcon.contentTintColor = NordTheme.mutedText
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NordTheme.sansFont(size: 12, weight: .regular)
        searchField.textColor = NordTheme.primaryText
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Search clips & OCR…",
            attributes: [.foregroundColor: NordTheme.mutedText, .font: NordTheme.sansFont(size: 11.5)]
        )
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        clearSearchBtn.isHidden = true
        clearSearchBtn.onClick = { [weak self] in
            self?.setSearchQuery("")
        }

        searchPill.addSubview(searchIcon)
        searchPill.addSubview(searchField)
        searchPill.addSubview(clearSearchBtn)

        NSLayoutConstraint.activate([
            searchPill.heightAnchor.constraint(equalToConstant: 30),
            searchPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            searchPill.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            searchIcon.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: 10),
            searchIcon.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: clearSearchBtn.leadingAnchor, constant: -4),
            searchField.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            clearSearchBtn.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -6),
            clearSearchBtn.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor)
        ])

        // Type Filter Capsule
        let filterCapsule = NSView()
        filterCapsule.wantsLayer = true
        filterCapsule.layer?.backgroundColor = NordTheme.pillContainerFill.cgColor
        filterCapsule.layer?.cornerRadius = 15
        filterCapsule.layer?.cornerCurve = .continuous
        filterCapsule.layer?.borderWidth = 1
        filterCapsule.layer?.borderColor = NordTheme.pillContainerBorder.cgColor
        filterCapsule.translatesAutoresizingMaskIntoConstraints = false

        filterStack.orientation = .horizontal
        filterStack.alignment = .centerY
        filterStack.spacing = 2
        filterStack.translatesAutoresizingMaskIntoConstraints = false
        filterCapsule.addSubview(filterStack)

        NSLayoutConstraint.activate([
            filterCapsule.heightAnchor.constraint(equalToConstant: 30),
            filterStack.leadingAnchor.constraint(equalTo: filterCapsule.leadingAnchor, constant: 3),
            filterStack.trailingAnchor.constraint(equalTo: filterCapsule.trailingAnchor, constant: -3),
            filterStack.centerYAnchor.constraint(equalTo: filterCapsule.centerYAnchor)
        ])

        countLabel.font = NordTheme.monoFont(size: 10.5, weight: .medium)
        countLabel.textColor = NordTheme.mutedText
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let settingsBtn = CircularGlassButton(symbolName: "gearshape", size: 28, iconPointSize: 12, tooltip: "Settings (⌘,)")
        settingsBtn.onClick = { [weak self] in
            self?.dismiss()
            self?.onOpenSettings()
        }

        topBar.addSubview(brandIcon)
        topBar.addSubview(pinCapsule)
        topBar.addSubview(searchPill)
        topBar.addSubview(filterCapsule)
        topBar.addSubview(countLabel)
        topBar.addSubview(settingsBtn)

        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(equalToConstant: 44),
            brandIcon.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            brandIcon.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            pinCapsule.leadingAnchor.constraint(equalTo: brandIcon.trailingAnchor, constant: 10),
            pinCapsule.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            searchPill.leadingAnchor.constraint(equalTo: pinCapsule.trailingAnchor, constant: 12),
            searchPill.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            searchPill.trailingAnchor.constraint(lessThanOrEqualTo: filterCapsule.leadingAnchor, constant: -12),

            filterCapsule.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -10),
            filterCapsule.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            countLabel.trailingAnchor.constraint(equalTo: settingsBtn.leadingAnchor, constant: -10),
            countLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            settingsBtn.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            settingsBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        ])

        let topDivider = NSView()
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = NordTheme.hairline.cgColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        // Horizontal Card Strip
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        cardStack.orientation = .horizontal
        cardStack.alignment = .centerY
        cardStack.spacing = 12
        cardStack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        let docView = FirstClickView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: docView.topAnchor),
            cardStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            cardStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            docView.heightAnchor.constraint(equalToConstant: 218)
        ])
        scrollView.documentView = docView

        emptyLabel.font = NordTheme.sansFont(size: 13, weight: .medium)
        emptyLabel.textColor = NordTheme.mutedText
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        // Bottom Keyboard Hint Bar
        let hintLabel = NSTextField(labelWithString: "⏎ Paste   ·   ⇧⏎ Plain   ·   ⌘1–9 Quick   ·   Space Preview   ·   ⌘K Transform   ·   ⌫ Delete   ·   Esc Close")
        hintLabel.font = NordTheme.monoFont(size: 9.5, weight: .regular)
        hintLabel.textColor = NSColor.white.withAlphaComponent(0.36)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(topBar)
        root.addSubview(topDivider)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)
        root.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            topDivider.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 2),
            topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: 218),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -9)
        ])

        rebuildFilterChips()
    }

    // MARK: - Show / Dismiss with 120Hz/165Hz GPU CALayer Spring

    public func toggle() {
        if isVisible {
            dismiss()
        } else {
            show()
        }
    }

    public func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }

        isAnimatingOut = false
        reloadData()
        positionOnActiveScreen()

        state.open()
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()

        guard let layer = glassView.layer else { return }
        layer.removeAllAnimations()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
            return
        }

        let startOffset: CGFloat = -(panel.frame.height * 0.35)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1.0
        CATransaction.commit()

        let spring = CASpringAnimation(keyPath: "transform.translation.y")
        spring.fromValue = startOffset
        spring.toValue = 0
        spring.mass = 1.0
        spring.stiffness = 340
        spring.damping = 29
        spring.duration = spring.settlingDuration
        spring.isRemovedOnCompletion = true
        layer.add(spring, forKey: "drawerSlideIn")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.15
        fade.isRemovedOnCompletion = true
        layer.add(fade, forKey: "drawerFadeIn")
    }

    public func dismiss() {
        previewController.dismiss()
        transformController.dismiss()
        removeMonitors()

        guard panel.isVisible else {
            state.close()
            return
        }
        state.close()
        isAnimatingOut = true
        panel.ignoresMouseEvents = true

        guard let layer = glassView.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.orderOut(nil)
            isAnimatingOut = false
            return
        }

        let targetOffset: CGFloat = -(panel.frame.height + 24)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.isAnimatingOut else { return }
            self.panel.orderOut(nil)
            self.glassView.layer?.transform = CATransform3DIdentity
            self.glassView.layer?.opacity = 1.0
            self.isAnimatingOut = false
        }

        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = 0
        slide.toValue = targetOffset
        slide.duration = 0.16
        slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
        slide.fillMode = .forwards
        slide.isRemovedOnCompletion = false
        layer.add(slide, forKey: "drawerSlideOut")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.14
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "drawerFadeOut")
        CATransaction.commit()
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        let width = min(visible.width - 28, 1520)
        let height: CGFloat = 306
        let x = visible.midX - width / 2
        let y = visible.minY + 14
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    // MARK: - Data & UI Updates

    public func reloadData() {
        pinboards = (try? store.listPinboards()) ?? []
        rebuildPinboardTabs()

        let query = ClipQuery(
            searchText: state.searchQuery,
            kind: state.activeKindFilter,
            pinboardID: state.activePinboardID,
            limit: 80
        )
        clips = (try? store.fetchClips(query: query)) ?? []
        state.setItemsCount(clips.count)
        countLabel.stringValue = "\(clips.count)"
        rebuildCards()
    }

    public func setSearchQuery(_ query: String) {
        state.searchQuery = query
        searchField.stringValue = query
        clearSearchBtn.isHidden = query.isEmpty
        reloadData()
    }

    public func toggleTransformsForSelected() {
        guard state.selectedIndex < clips.count else { return }
        let item = clips[state.selectedIndex]
        previewController.dismiss()
        transformController.toggle(for: item, above: panel.frame) { [weak self] transformed in
            self?.pasteString(transformed)
        }
    }

    public func togglePreviewForSelected() {
        guard state.selectedIndex < clips.count else { return }
        let item = clips[state.selectedIndex]
        transformController.dismiss()
        previewController.toggle(for: item, above: panel.frame) { [weak self] in
            self?.pasteItem(item, plainText: false)
        }
    }

    private func rebuildPinboardTabs() {
        pinboardStack.arrangedSubviews.forEach {
            pinboardStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let allPill = CapsulePillButton(title: "ALL", mono: true, fontSize: 10.5)
        allPill.isSelected = (state.activePinboardID == nil)
        allPill.onClick = { [weak self] in
            self?.state.activePinboardID = nil
            self?.reloadData()
        }
        pinboardStack.addArrangedSubview(allPill)

        for board in pinboards {
            let pill = CapsulePillButton(title: board.name.uppercased(), accentHex: board.colorHex, mono: true, fontSize: 10.5)
            pill.isSelected = (state.activePinboardID == board.id)
            pill.onClick = { [weak self] in
                self?.state.activePinboardID = board.id
                self?.reloadData()
            }
            pinboardStack.addArrangedSubview(pill)
        }

        let addBtn = CapsulePillButton(title: "+", mono: true, fontSize: 12)
        addBtn.onClick = { [weak self] in self?.promptNewPinboard() }
        pinboardStack.addArrangedSubview(addBtn)
    }

    private func rebuildFilterChips() {
        filterStack.arrangedSubviews.forEach {
            filterStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let allKind = CapsulePillButton(title: "All", fontSize: 10.5)
        allKind.isSelected = (state.activeKindFilter == nil)
        allKind.onClick = { [weak self] in
            self?.state.activeKindFilter = nil
            self?.rebuildFilterChips()
            self?.reloadData()
        }
        filterStack.addArrangedSubview(allKind)

        let filterKinds: [ClipKind] = [.code, .link, .image, .color, .file]
        for kind in filterKinds {
            let chip = CapsulePillButton(title: kind.displayName, accentHex: kind.accentHex, fontSize: 10.5)
            chip.isSelected = (state.activeKindFilter == kind)
            chip.onClick = { [weak self] in
                self?.state.activeKindFilter = (self?.state.activeKindFilter == kind) ? nil : kind
                self?.rebuildFilterChips()
                self?.reloadData()
            }
            filterStack.addArrangedSubview(chip)
        }
    }

    private func rebuildCards() {
        cardStack.arrangedSubviews.forEach {
            cardStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        cardViews.removeAll()

        let maskSecrets = settingsProvider().maskSecretsInPreview
        emptyLabel.isHidden = !clips.isEmpty

        for (idx, item) in clips.enumerated() {
            let card = ClipCardView(
                item: item,
                index: idx,
                isSelected: idx == state.selectedIndex,
                maskSecrets: maskSecrets
            )
            card.pinboardsProvider = { [weak self] in self?.pinboards ?? [] }
            card.onSelect = { [weak self] in
                self?.selectCard(at: idx)
            }
            card.onPaste = { [weak self] plain in
                self?.pasteItem(item, plainText: plain)
            }
            card.onPreview = { [weak self] in
                self?.selectCard(at: idx)
                self?.togglePreviewForSelected()
            }
            card.onTransform = { [weak self] in
                self?.selectCard(at: idx)
                self?.toggleTransformsForSelected()
            }
            card.onDelete = { [weak self] in
                try? self?.store.deleteClip(id: item.id)
                self?.reloadData()
            }
            card.onTogglePinboard = { [weak self] boardID in
                guard let self else { return }
                if item.pinboardIDs.contains(boardID) {
                    try? self.store.remove(clipID: item.id, fromPinboard: boardID)
                } else {
                    try? self.store.assign(clipID: item.id, toPinboard: boardID)
                }
                self.reloadData()
            }
            cardStack.addArrangedSubview(card)
            cardViews.append(card)
        }
    }

    private func selectCard(at index: Int) {
        state.select(index: index)
        for (i, cv) in cardViews.enumerated() {
            cv.isSelected = (i == state.selectedIndex)
        }
        if index < cardViews.count {
            cardViews[index].scrollToVisible(cardViews[index].bounds.insetBy(dx: -24, dy: 0))
        }
    }

    // MARK: - Paste Execution

    private func pasteItem(_ item: ClipItem, plainText: Bool) {
        let pb = NSPasteboard.general
        monitor.suppressNextCapture()
        pb.clearContents()

        let forcePlain = plainText || settingsProvider().pastePlainTextByDefault
        if !forcePlain, item.kind == .image, let path = item.imagePath, let img = NSImage(contentsOfFile: path) {
            pb.writeObjects([img])
        } else if !forcePlain, item.kind == .file, !item.filePaths.isEmpty {
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            pb.writeObjects(urls)
        } else {
            pb.setString(item.textContent, forType: .string)
        }

        finishPasteIntoPreviousApp()
    }

    private func pasteString(_ text: String) {
        let pb = NSPasteboard.general
        monitor.suppressNextCapture()
        pb.clearContents()
        pb.setString(text, forType: .string)
        finishPasteIntoPreviousApp()
    }

    private func finishPasteIntoPreviousApp() {
        let targetApp = previousApp
        dismiss()
        targetApp?.activate(options: [])

        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            let src = CGEventSource(stateID: .hidSystemState)
            let vDown = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: true) // 'v'
            vDown?.flags = .maskCommand
            let vUp = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: false)
            vUp?.flags = .maskCommand
            vDown?.post(tap: .cghidEventTap)
            vUp?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Keyboard & Monitors

    public func controlTextDidChange(_ obj: Notification) {
        state.searchQuery = searchField.stringValue
        clearSearchBtn.isHidden = state.searchQuery.isEmpty
        reloadData()
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Esc
        if event.keyCode == 53 {
            if previewController.isVisible {
                previewController.dismiss()
                return true
            }
            if transformController.isVisible {
                transformController.dismiss()
                return true
            }
            if !state.searchQuery.isEmpty {
                setSearchQuery("")
                return true
            }
            dismiss()
            return true
        }

        // Left / Right arrows
        if event.keyCode == 123 {
            let next = state.moveSelection(delta: -1)
            selectCard(at: next)
            return true
        }
        if event.keyCode == 124 {
            let next = state.moveSelection(delta: 1)
            selectCard(at: next)
            return true
        }

        // Return / Enter
        if event.keyCode == 36 || event.keyCode == 76 {
            guard state.selectedIndex < clips.count else { return true }
            pasteItem(clips[state.selectedIndex], plainText: mods.contains(.shift))
            return true
        }

        // Space -> Quick Preview (only when search field isn't actively receiving a space in middle of query)
        if event.keyCode == 49 && mods.isEmpty && state.searchQuery.isEmpty {
            togglePreviewForSelected()
            return true
        }

        // Cmd+K -> Transform popover
        if mods == .command && event.charactersIgnoringModifiers?.lowercased() == "k" {
            toggleTransformsForSelected()
            return true
        }

        // Cmd+, -> Settings
        if mods == .command && event.charactersIgnoringModifiers == "," {
            dismiss()
            onOpenSettings()
            return true
        }

        // Cmd+1..9 -> Direct paste
        if mods == .command, let ch = event.charactersIgnoringModifiers, let digit = Int(ch), digit >= 1, digit <= 9 {
            let idx = digit - 1
            if idx < clips.count {
                pasteItem(clips[idx], plainText: false)
            }
            return true
        }

        // Forward Delete or Cmd+Backspace -> delete selected clip
        if (event.keyCode == 117) || (mods == .command && event.keyCode == 51) {
            if state.selectedIndex < clips.count {
                try? store.deleteClip(id: clips[state.selectedIndex].id)
                reloadData()
            }
            return true
        }

        // Type-anywhere-to-search: route printable chars directly to searchField
        if mods.isEmpty || mods == .shift,
           let chars = event.characters, !chars.isEmpty,
           panel.firstResponder != searchField.currentEditor() {
            if event.keyCode == 51 && !state.searchQuery.isEmpty {
                setSearchQuery(String(state.searchQuery.dropLast()))
                return true
            }
            let scalar = chars.unicodeScalars.first!
            if !CharacterSet.controlCharacters.contains(scalar) {
                panel.makeFirstResponder(searchField)
                setSearchQuery(state.searchQuery + chars)
                return true
            }
        }

        return false
    }

    private func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible else { return }
            let loc = NSEvent.mouseLocation
            if !self.panel.frame.contains(loc) &&
                !self.previewController.contains(loc) &&
                !self.transformController.contains(loc) {
                self.dismiss()
            }
        }
    }

    private func removeMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }

    private func promptNewPinboard() {
        let alert = NSAlert()
        alert.messageText = "New Pinboard"
        alert.informativeText = "Give your pinboard a short name (e.g. Snippets, Colors, Prompts)."
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.placeholderString = "Pinboard name"
        alert.accessoryView = input

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                let palette = ["#88C0D0", "#D08770", "#A3BE8C", "#EBCB8B", "#B48EAD"]
                let color = palette[pinboards.count % palette.count]
                if let created = try? store.createPinboard(name: name, colorHex: color) {
                    state.activePinboardID = created.id
                    reloadData()
                }
            }
        }
    }
}
