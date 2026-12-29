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
    public var onCapture: ((UInt32) -> Void)?
    public var onEditImage: ((ClipItem) -> Void)?
    public var onOCRImage: ((ClipItem) -> Void)?
    public var onAddToPasteQueue: (([ClipItem]) -> Void)?
    public var onResizeHeight: ((Double) -> Void)?
    private let store: DatabaseStore
    private let monitor: ClipboardMonitor
    private let settingsProvider: () -> ClipdeckSettings
    private let onOpenSettings: () -> Void

    private let panel: KeyableDrawerPanel
    private let glassView: GlassSurfaceView
    private let pinboardStack = NSStackView()
    private let filterStack = NSStackView()
    private let filterIndicator = NSView()
    private var filterIndicatorPlaced = false
    private let searchField = NSTextField()
    private let clearSearchBtn = CircularGlassButton(symbolName: "xmark", size: 18, iconPointSize: 8.5, tooltip: "Clear search")
    private let countLabel = NSTextField(labelWithString: "0")
    private let scrollView = HorizontalWheelScrollView()
    private let cardStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No clips match your filter.")

    private let previewController = QuickPreviewPanelController()
    private let transformController = TransformPopoverController()
    private let labelsEditor = ClipLabelsEditorController()

    private var state = DrawerState()
    private var clips: [ClipItem] = []
    private var pinboards: [Pinboard] = []
    private var cardViews: [ClipCardSlotView] = []
    /// Cards built earlier, keyed by clip id, reused when the same clip is shown again.
    private var cardCache: [String: (item: ClipItem, masked: Bool, card: ClipCardView)] = [:]
    private var scrollObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isAnimatingOut = false
    private var gifFilterActive = false
    private var isDraggingCard = false
    private var cardWantsPreviewOnSpace = false
    /// Serial queue for deletes and undo restores, so an undo always runs after the delete it reverts.
    private let deleteQueue = DispatchQueue(label: "io.clipdeck.drawer.delete", qos: .userInitiated)
    private var pendingDeletedIDs: Set<String> = []
    private lazy var undoHistory = ClipUndoManager(store: store)
    private let undoButton = CircularGlassButton(symbolName: "arrow.uturn.backward", size: 22, iconPointSize: 10, tooltip: "Undo (⌘Z)")
    private lazy var pinboardEditor = PinboardEditorController(store: store) { [weak self] in
        self?.reloadData()
    }
    private var dragLeftDrawer = false
    private var dropHighlightLayer: CALayer?
    /// The open clip or color editor; the drawer hides while it is shown and returns when it closes.
    private var contentEditor: NSWindowController?

    private let searchPill = NSView()
    private let suggestionsView = SearchSuggestionListView()
    private var cachedSourceApps: [(bundleID: String, name: String)]?
    private let filterBarContainer = NSView()
    private let filterBar = NSStackView()
    private var suggestionsActive = false
    private var activeWindowContext: ActiveWindowContext?
    private var suggestionsBtn: CircularGlassButton?
#if DEBUG
    private var auditWindowRef: NSWindowController?
    private var auditSuppressRecentSearch = false
#endif
    private var filterBarHeight: NSLayoutConstraint?
    /// Search filters picked from suggestions; they combine with the type tab and the search text.
    private var filterKinds: Set<ClipKind> = []
    private var filterApps: [(bundleID: String, name: String)] = []
    private var filterDateRange: DateRangeFilter?
    /// A longer list kept after Jump to Original, used only while that tab is shown unfiltered.
    private var expandedLimit: (pinboardID: String?, limit: Int)?
    public let lockedSession = LockedPinboardSession()
    private var lockCheckTimer: Timer?
    private static let pageLimit = 80
    private static let baseHeight: CGFloat = 306
    private static let filterBarRowHeight: CGFloat = 28
    private static let recentSearchesKey = "drawerRecentSearches"
    private static let recentSearchLimit = 8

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
        observeScrolling()
        reloadData()
        labelsEditor.onClose = { [weak self] in
            guard let self, self.isVisible else { return }
            self.panel.makeKey()
        }
    }

    public var isVisible: Bool { state.isVisible && panel.isVisible }

    private func configurePanel() {
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false

        let host = DrawerDropHostView(frame: panel.contentRect(forFrameRect: panel.frame))
        host.dropDelegate = self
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
        searchPill.wantsLayer = true
        searchPill.layer?.backgroundColor = NordTheme.pillContainerFill.cgColor
        searchPill.layer?.cornerRadius = 15
        searchPill.layer?.cornerCurve = .continuous
        searchPill.layer?.borderWidth = 1
        searchPill.layer?.borderColor = NordTheme.hairline.cgColor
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
        filterIndicator.wantsLayer = true
        filterIndicator.layer?.backgroundColor = NordTheme.pillActiveFill.cgColor
        filterIndicator.layer?.borderColor = NordTheme.pillActiveBorder.cgColor
        filterIndicator.layer?.borderWidth = 1
        filterIndicator.layer?.cornerRadius = 12
        filterIndicator.layer?.cornerCurve = .continuous
        filterCapsule.addSubview(filterIndicator)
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

        let sugBtn = CircularGlassButton(symbolName: "sparkles", size: 28, iconPointSize: 12, tooltip: "Context Suggestions (opt-in)")
        sugBtn.onClick = { [weak self] in self?.toggleContextSuggestions() }
        self.suggestionsBtn = sugBtn

        let newClipBtn = CircularGlassButton(symbolName: "plus", size: 28, iconPointSize: 12, tooltip: "New Clip (⌘N)")
        newClipBtn.onClick = { [weak self] in self?.createClip() }

        let captureBtn = CircularGlassButton(symbolName: "camera.viewfinder", size: 28, iconPointSize: 12, tooltip: "Capture screenshot")
        captureBtn.onClick = { [weak self, weak captureBtn] in
            guard let self, let button = captureBtn else { return }
            let menu = NSMenu()
            for (title, id) in [("Region Capture", 2), ("Window Capture", 3), ("Scrolling Capture", 4), ("Quick OCR Capture", 5)] {
                let entry = NSMenuItem(title: title, action: #selector(self.captureMenuAction(_:)), keyEquivalent: ""); entry.tag = id; entry.target = self; menu.addItem(entry)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
        }
        topBar.addSubview(sugBtn)
        topBar.addSubview(newClipBtn)
        topBar.addSubview(captureBtn)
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

            countLabel.trailingAnchor.constraint(equalTo: sugBtn.leadingAnchor, constant: -10),
            sugBtn.trailingAnchor.constraint(equalTo: newClipBtn.leadingAnchor, constant: -6),
            sugBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            newClipBtn.trailingAnchor.constraint(equalTo: captureBtn.leadingAnchor, constant: -6),
            newClipBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            captureBtn.trailingAnchor.constraint(equalTo: settingsBtn.leadingAnchor, constant: -6),
            captureBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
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
            docView.heightAnchor.constraint(greaterThanOrEqualToConstant: 112)
        ])
        scrollView.documentView = docView
        docView.heightAnchor.constraint(equalTo: scrollView.heightAnchor).isActive = true

        emptyLabel.font = NordTheme.sansFont(size: 13, weight: .medium)
        emptyLabel.textColor = NordTheme.mutedText
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        // Bottom Keyboard Hint Bar
        let hintLabel = NSTextField(labelWithString: "⏎ Paste   ·   ⇧⏎ Plain   ·   ⌘1–9 Quick   ·   Space Preview   ·   ⌘F Search   ·   ⌘K Transform   ·   ⌘R Title   ·   ⌘E Edit   ·   ⌘N New   ·   ⌫ Delete   ·   Esc Close")
        hintLabel.font = NordTheme.monoFont(size: 9.5, weight: .regular)
        hintLabel.textColor = NordTheme.secondaryText
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        // Active search filters: one compact row under the top bar, shown only while a filter is set.
        filterBarContainer.wantsLayer = true
        filterBarContainer.layer?.masksToBounds = true
        filterBarContainer.isHidden = true
        filterBarContainer.translatesAutoresizingMaskIntoConstraints = false
        filterBar.orientation = .horizontal
        filterBar.alignment = .centerY
        filterBar.spacing = 8
        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBarContainer.addSubview(filterBar)
        let barHeight = filterBarContainer.heightAnchor.constraint(equalToConstant: 0)
        filterBarHeight = barHeight
        let barTrailing = filterBar.trailingAnchor.constraint(lessThanOrEqualTo: filterBarContainer.trailingAnchor)
        barTrailing.priority = .defaultHigh

        let resizeHandle = DrawerResizeHandleView()
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.onDragDelta = { [weak self] dy in
            guard let self else { return }
            let screen = self.panel.screen ?? NSScreen.main
            let visibleH = screen?.visibleFrame.height ?? 900
            let filterH = self.filterBarHeight?.constant ?? 0
            let nextBase = DrawerLayoutMetrics.clampedHeight((self.panel.frame.height - filterH) + dy, visibleDisplayHeight: visibleH)
            var f = self.panel.frame
            f.size.height = nextBase + filterH
            self.panel.setFrame(f, display: true)
            self.onResizeHeight?(Double(nextBase))
        }
        root.addSubview(resizeHandle)
        NSLayoutConstraint.activate([
            resizeHandle.topAnchor.constraint(equalTo: root.topAnchor),
            resizeHandle.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 60),
            resizeHandle.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -60),
            resizeHandle.heightAnchor.constraint(equalToConstant: 8)
        ])
        root.addSubview(topBar)
        root.addSubview(filterBarContainer)
        root.addSubview(topDivider)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)
        root.addSubview(hintLabel)

        undoButton.isHidden = true
        undoButton.onClick = { [weak self] in self?.performUndo() }
        root.addSubview(undoButton)

        // Added last so the dropdown draws over the card strip.
        suggestionsView.isHidden = true
        suggestionsView.onSelect = { [weak self] entry in
            self?.applySuggestion(entry)
        }
        root.addSubview(suggestionsView)

        NSLayoutConstraint.activate([
            undoButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            undoButton.centerYAnchor.constraint(equalTo: hintLabel.centerYAnchor),

            topBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            barHeight,
            filterBarContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            filterBarContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            filterBarContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            filterBar.leadingAnchor.constraint(equalTo: filterBarContainer.leadingAnchor),
            filterBar.topAnchor.constraint(equalTo: filterBarContainer.topAnchor),
            barTrailing,

            suggestionsView.topAnchor.constraint(equalTo: searchPill.bottomAnchor, constant: 4),
            suggestionsView.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor),
            suggestionsView.widthAnchor.constraint(equalToConstant: 300),

            topDivider.topAnchor.constraint(equalTo: filterBarContainer.bottomAnchor, constant: 2),
            topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -4),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -9)
        ])

        rebuildFilterChips()
    }

    @objc private func captureMenuAction(_ sender: NSMenuItem) { onCapture?(UInt32(sender.tag)) }

    // MARK: - Show / Dismiss with 120Hz/165Hz GPU CALayer Spring

    public func toggle() {
        if isVisible {
            dismiss()
        } else {
            show()
        }
    }

    /// The global opening shortcut: toggles the drawer, or cycles pinboards while open when that option is on.
    public func handleActivationShortcut() {
        if isVisible && settingsProvider().cyclePinboardsOnRepeatShortcut {
            cyclePinboard(delta: 1)
        } else {
            toggle()
        }
    }

    private func cyclePinboard(delta: Int) {
        state.cyclePinboard(pinboardIDs: pinboards.map(\.id), delta: delta)
        reloadData()
    }

    public func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }

        isAnimatingOut = false
        cachedSourceApps = nil
        lockedSession.checkAutoLock()
        lockedSession.markDrawerEntered()
        reloadData()
        positionOnActiveScreen()

        state.open()
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()
        prewarmFilterCards()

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

    public func dismiss(animated: Bool = true) {
        if suggestionsActive || activeWindowContext != nil {
            suggestionsActive = false
            activeWindowContext = nil
            suggestionsBtn?.layer?.borderColor = nil
            suggestionsBtn?.layer?.borderWidth = 0
        }
        cardViews.forEach { $0.card?.setOnscreen(false) }
        previewController.dismiss()
        transformController.dismiss()
        removeMonitors()
        state.close()
        labelsEditor.dismiss()
        hideSuggestions()
#if DEBUG
        if !auditSuppressRecentSearch { rememberRecentSearch(state.searchQuery) }
        auditSuppressRecentSearch = false
#else
        rememberRecentSearch(state.searchQuery)
#endif
        expandedLimit = nil
        lockedSession.markDrawerLeft()

        guard panel.isVisible else {
            state.close()
            return
        }
        state.close()
        isAnimatingOut = true
        panel.ignoresMouseEvents = true

        guard animated, let layer = glassView.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            glassView.layer?.removeAllAnimations()
            glassView.layer?.transform = CATransform3DIdentity
            glassView.layer?.opacity = 1.0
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
        let requested = CGFloat(settingsProvider().drawerHeight ?? Double(Self.baseHeight))
        let baseH = DrawerLayoutMetrics.clampedHeight(requested, visibleDisplayHeight: visible.height)
        let height = baseH + (filterBarHeight?.constant ?? 0)
        let x = visible.midX - width / 2
        let y = visible.minY + 14
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    // MARK: - Data & UI Updates

    /// Reloads clips; when `keepingSelectionOn` names a clip that is still listed, it stays selected.
    private func currentQuery() -> ClipQuery {
        let baseLimit: Int
        if let expanded = expandedLimit,
           expanded.pinboardID == state.activePinboardID,
           state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !hasActiveSearchFilters {
            baseLimit = max(Self.pageLimit, expanded.limit)
        } else {
            baseLimit = Self.pageLimit
        }
        var q = ClipQuery(
            searchText: state.searchQuery,
            kind: state.activeKindFilter,
            pinboardID: state.activePinboardID,
            gifOnly: gifFilterActive,
            limit: baseLimit
        )
        q.kinds = filterKinds
        q.sourceAppBundleIDs = Set(filterApps.map(\.bundleID))
        q.dateRange = filterDateRange
        q.unlockedPinboardIDs = lockedSession.unlockedPinboardIDs
        return q
    }

    private var hasActiveSearchFilters: Bool {
        !filterKinds.isEmpty || !filterApps.isEmpty || filterDateRange != nil
    }

    private func updateFilterBar() {
        for view in filterBar.arrangedSubviews {
            filterBar.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        func addChip(_ title: String, onRemove: @escaping () -> Void) {
            filterBar.addArrangedSubview(FilterChipView(title: title, onRemove: onRemove))
        }
        for kind in ClipKind.allCases where filterKinds.contains(kind) {
            addChip("Type: \(kind.displayName)") { [weak self] in
                self?.filterKinds.remove(kind)
                self?.updateFilterBar()
                self?.reloadData()
            }
        }
        for app in filterApps {
            addChip("App: \(app.name)") { [weak self] in
                self?.filterApps.removeAll { $0.bundleID == app.bundleID }
                self?.updateFilterBar()
                self?.reloadData()
            }
        }
        if let range = filterDateRange {
            addChip("Date: \(range.title)") { [weak self] in
                self?.filterDateRange = nil
                self?.updateFilterBar()
                self?.reloadData()
            }
        }
        let showBar = hasActiveSearchFilters
        if showBar {
            let clearBtn = NSButton(title: "Clear", target: self, action: #selector(clearAllSearchFilters))
            clearBtn.isBordered = false
            clearBtn.font = NordTheme.sansFont(size: 10.5, weight: .medium)
            clearBtn.contentTintColor = NordTheme.secondaryText
            filterBar.addArrangedSubview(clearBtn)
        }
        filterBarContainer.isHidden = !showBar
        filterBarHeight?.constant = showBar ? Self.filterBarRowHeight : 0
        if isVisible { positionOnActiveScreen() }
    }

    @objc private func clearAllSearchFilters() {
        filterKinds.removeAll()
        filterApps.removeAll()
        filterDateRange = nil
        updateFilterBar()
        reloadData()
    }

    private func sourceAppsList() -> [(bundleID: String, name: String)] {
        if let cached = cachedSourceApps { return cached }
        let loaded = (try? store.distinctSourceApps()) ?? []
        cachedSourceApps = loaded
        return loaded
    }

    private func recentSearches() -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.recentSearchesKey) ?? []
    }

    private func hideSuggestions() {
        suggestionsView.update(entries: [])
    }

    private func rememberRecentSearch(_ query: String) {
        recordRecentSearch(query)
    }

    private func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        var recent = recentSearches().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        recent.insert(trimmed, at: 0)
        if recent.count > Self.recentSearchLimit { recent = Array(recent.prefix(Self.recentSearchLimit)) }
        UserDefaults.standard.set(recent, forKey: Self.recentSearchesKey)
    }

    private func updateSuggestions() {
        guard panel.firstResponder == searchField.currentEditor() else {
            suggestionsView.update(entries: [])
            return
        }
        let text = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries: [SearchSuggestionListView.Entry] = []
        if text.isEmpty {
            entries = recentSearches().prefix(6).map { .recent($0) }
        } else {
            let filters = SearchSuggestions.suggest(for: text, availableApps: sourceAppsList())
            entries = filters.map { .filter($0) }
            let matchingRecent = recentSearches().filter {
                $0.localizedCaseInsensitiveContains(text) && $0.caseInsensitiveCompare(text) != .orderedSame
            }
            entries.append(contentsOf: matchingRecent.prefix(3).map { .recent($0) })
        }
        suggestionsView.update(entries: entries)
    }

    private func applySuggestion(_ entry: SearchSuggestionListView.Entry) {
        switch entry {
        case .filter(.kind(let kind)):
            filterKinds.insert(kind)
            state.searchQuery = ""
            searchField.stringValue = ""
            clearSearchBtn.isHidden = true
            updateFilterBar()
        case .filter(.sourceApp(let bundleID, let name)):
            if !filterApps.contains(where: { $0.bundleID == bundleID }) {
                filterApps.append((bundleID: bundleID, name: name))
            }
            state.searchQuery = ""
            searchField.stringValue = ""
            clearSearchBtn.isHidden = true
            updateFilterBar()
        case .filter(.dateRange(let range)):
            filterDateRange = range
            state.searchQuery = ""
            searchField.stringValue = ""
            clearSearchBtn.isHidden = true
            updateFilterBar()
        case .recent(let query):
            state.searchQuery = query
            searchField.stringValue = query
            clearSearchBtn.isHidden = query.isEmpty
        }
        suggestionsView.update(entries: [])
        reloadData()
    }

    private func focusSearchField() {
        panel.makeFirstResponder(searchField)
        updateSuggestions()
    }

    private func toggleSearchFocus() {
        if panel.firstResponder == searchField.currentEditor() {
            suggestionsView.update(entries: [])
            panel.makeFirstResponder(panel.contentView)
            focusSelectedCard()
        } else {
            focusSearchField()
        }
    }

    private func jumpToOriginal(_ item: ClipItem) {
        let location = try? store.locateClip(id: item.id, inPinboard: state.activePinboardID)
        guard let location else {
            FloatingToast.show("Original item not found")
            return
        }
        state.activePinboardID = location.pinboardID
        state.activeKindFilter = nil
        gifFilterActive = false
        filterKinds.removeAll()
        filterApps.removeAll()
        filterDateRange = nil
        state.searchQuery = ""
        searchField.stringValue = ""
        clearSearchBtn.isHidden = true
        suggestionsView.update(entries: [])
        expandedLimit = (pinboardID: location.pinboardID, limit: max(Self.pageLimit, location.position + 12))
        updateFilterBar()
        reloadData(keepingSelectionOn: item.id)
        if let idx = clips.firstIndex(where: { $0.id == item.id }) {
            selectCard(at: idx)
        }
    }

    private func locationBadgeText(for item: ClipItem) -> String? {
        guard currentQuery().isGlobalSearch else { return nil }
        if !item.pinboardIDs.isEmpty {
            let names = item.pinboardIDs.compactMap { id in pinboards.first(where: { $0.id == id })?.name }
            if !names.isEmpty { return names.joined(separator: ", ") }
        }
        return "History"
    }

    public func reloadData(keepingSelectionOn clipID: String? = nil, rebuildingPinboards: Bool = true) {
        if rebuildingPinboards {
            pinboards = (try? store.listPinboards()) ?? []
            rebuildPinboardTabs()
        }

        var fetched = visibleClips(matching: currentQuery())
        if suggestionsActive, let ctx = activeWindowContext {
            let ignored = Set(settingsProvider().ignoredBundleIDs)
            switch ContextSuggestionRanker.rank(candidates: fetched, context: ctx, ignoredBundleIDs: ignored, limit: 12) {
            case .suggestions(let ranked):
                fetched = ranked
            case .excluded(let reason):
                fetched = []
                FloatingToast.show(reason)
            }
        }
        clips = fetched
        state.setItemsCount(clips.count)
        if let clipID, let index = clips.firstIndex(where: { $0.id == clipID }) {
            state.select(index: index)
        }
        if !state.selectedClipIDs.isEmpty {
            let listed = Set(clips.map(\.id))
            state.selectedClipIDs.removeAll { !listed.contains($0) }
            if !state.isMultiSelecting { state.clearMultiSelection() }
        }
        countLabel.stringValue = "\(clips.count)"
        rebuildCards()
    }

    public func pasteSingleFromQueue(_ item: ClipItem, plainText: Bool) {
        pasteItem(item, plainText: plainText)
    }

    public func pasteBulkFromQueue(_ items: [ClipItem], plainText: Bool) {
        pasteClips(items, plainText: plainText)
    }


    public func toggleContextSuggestions(overrideContext: ActiveWindowContext? = nil) {
        suggestionsActive.toggle()
        if suggestionsActive {
            if let overrideContext {
                activeWindowContext = overrideContext
            } else {
                let app = previousApp
                var winTitle: String?
                if let pid = app?.processIdentifier,
                   let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                    for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
                        if let t = w[kCGWindowName as String] as? String, !t.isEmpty { winTitle = t; break }
                    }
                }
                activeWindowContext = ActiveWindowContext(
                    appBundleID: app?.bundleIdentifier,
                    appName: app?.localizedName,
                    windowTitle: winTitle,
                    isPasswordField: false
                )
            }
            suggestionsBtn?.layer?.borderWidth = 1.5
            suggestionsBtn?.layer?.borderColor = NordTheme.accent(for: .link).cgColor
            let label = activeWindowContext?.appName ?? "Active App"
            FloatingToast.show("Context Suggestions · \(label)")
        } else {
            activeWindowContext = nil
            suggestionsBtn?.layer?.borderWidth = 0
            suggestionsBtn?.layer?.borderColor = nil
        }
        reloadData(rebuildingPinboards: false)
    }

#if DEBUG
    public func auditCloseAll() {
        previewController.dismiss()
        transformController.dismiss()
        auditWindowRef?.close()
        auditWindowRef = nil
        suggestionsView.update(entries: [])
        filterKinds.removeAll()
        filterApps.removeAll()
        searchField.stringValue = ""
        state.searchQuery = ""
        suggestionsActive = false
        suggestionsBtn?.layer?.borderColor = NSColor.clear.cgColor
        dismiss()
    }

    public func auditHoverCard(at index: Int) {
        if !panel.isVisible { show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, index >= 0, index < self.clips.count else { return }
            self.realize(index)?.auditSetHovered(true)
        }
    }

    public func auditSelectFirstCards(_ count: Int) {
        state.clearMultiSelection()
        let n = min(count, clips.count)
        for i in 0..<n {
            state.selectedClipIDs.append(clips[i].id)
        }
        rebuildCards()
    }

    public func auditApplyCombinedFilter(kind: ClipKind, query: String) {
        auditSuppressRecentSearch = true
        filterKinds = [kind]
        state.searchQuery = query
        searchField.stringValue = query
        clearSearchBtn.isHidden = query.isEmpty
        reloadData(rebuildingPinboards: false)
        rebuildFilterChips()
        panel.makeFirstResponder(searchField)
        updateSuggestions()
    }

    public func auditSetDrawerHeight(_ height: CGFloat) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleHeight = screen?.visibleFrame.height ?? 900
        let clamped = DrawerLayoutMetrics.clampedHeight(height, visibleDisplayHeight: visibleHeight)
        if let screen {
            let f = screen.visibleFrame
            panel.setFrame(NSRect(x: f.minX, y: f.minY, width: f.width, height: CGFloat(clamped)), display: true)
        }
        reloadData(rebuildingPinboards: false)
    }

    public func auditOpenEditor(mode: String) {
        if mode == "color" {
            let sample = ClipItem(kind: .color, contentHash: "audit-color", textContent: "#0A84FF", title: "#0A84FF", colorHex: "#0A84FF")
            let ed = ColorEditorWindowController(store: store, item: sample)
            auditWindowRef = ed
            ed.present()
        } else if mode == "link" {
            let sample = ClipItem(kind: .link, contentHash: "audit-link", textContent: "https://github.com/needleapdo0610/clipdeck", title: "Clipdeck", urlHost: "github.com")
            let ed = ClipEditorWindowController(store: store, mode: .edit(sample))
            auditWindowRef = ed
            ed.present()
        } else {
            let sample = ClipItem(kind: .text, contentHash: "audit-text", textContent: "This is a sample clipboard note with a few typpos for testing Writing Tools and on-device AI proofreading.", title: "Sample Note")
            let ed = ClipEditorWindowController(store: store, mode: .edit(sample))
            auditWindowRef = ed
            ed.present()
            if mode == "proofread" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { ed.triggerAuditProofread() }
            }
        }
    }

    public func auditOpenPDFPreview(url: URL) {
        let sample = ClipItem(kind: .file, contentHash: "audit-pdf", textContent: url.lastPathComponent, title: url.lastPathComponent, filePaths: [url.path])
        previewController.show(for: sample, above: panel.frame, onRename: {}, onPin: {}, onCopy: {}, onPaste: {})
    }

    public func auditOpenWebPreview(urlString: String) {
        if let wp = WebPreviewWindowController(urlString: urlString) {
            auditWindowRef = wp
            wp.showWindow(nil)
            wp.window?.makeKeyAndOrderFront(nil)
        }
    }

#endif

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
        previewController.toggle(for: item, above: panel.frame, onOpen: item.openableURL == nil ? nil : { [weak self] in
            self?.openItem(item)
        }, onEdit: { [weak self] in self?.onEditImage?(item) }, onOCR: { [weak self] in self?.onOCRImage?(item) }, onRename: { [weak self] in
            guard let self, self.state.selectedIndex < self.cardViews.count else { return }
            let slot = self.cardViews[self.state.selectedIndex]
            self.editLabels(item, anchoredTo: self.realize(self.state.selectedIndex) ?? slot)
        }, onPin: { [weak self] in
            guard let self, let firstBoard = self.pinboards.first else { FloatingToast.show("Create a pinboard first"); return }
            self.togglePinboard(firstBoard.id, for: [item])
        }, onEditLink: item.kind == .link ? { [weak self] in self?.editContent(item) } : nil, onCopy: { [weak self] in
            self?.copyItem(item)
        }, onPaste: { [weak self] in
            self?.pasteItem(item, plainText: false)
        })
    }

    private func rebuildPinboardTabs() {
        pinboardStack.arrangedSubviews.forEach {
            pinboardStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        _ = try? ClipImporter.ensureMemesPinboard(in: store)
        pinboards = (try? store.listPinboards()) ?? pinboards

        let allPill = CapsulePillButton(title: "ALL", mono: true, fontSize: 10.5)
        allPill.isSelected = (state.activePinboardID == nil)
        allPill.onClick = { [weak self] in
            self?.showPinboard(nil)
        }
        pinboardStack.addArrangedSubview(allPill)

        for board in pinboards {
            let pill = CapsulePillButton(title: board.name.uppercased(), accentHex: board.colorHex, mono: true, fontSize: 10.5)
            pill.isSelected = (state.activePinboardID == board.id)
            pill.onClick = { [weak self] in
                self?.showPinboard(board.id)
            }
            pill.dropPinboardID = board.id
            pill.dropDelegate = self
            pill.acceptsClipDrops = true
            pill.onRightClick = { [weak self, weak pill] event in
                guard let self, let pill else { return }
                self.showPinboardMenu(for: board, from: pill, event: event)
            }
            pinboardStack.addArrangedSubview(pill)
        }

        let addBtn = CapsulePillButton(title: "+", mono: true, fontSize: 12)
        addBtn.onClick = { [weak self] in self?.promptNewPinboard() }
        pinboardStack.addArrangedSubview(addBtn)

        let editBtn = CapsulePillButton(title: "Edit", mono: true, fontSize: 10.5)
        editBtn.onClick = { [weak self, weak editBtn] in
            guard let self, let editBtn else { return }
            self.pinboardEditor.toggle(relativeTo: editBtn)
        }
        pinboardStack.addArrangedSubview(editBtn)
    }

    /// Switches tabs; nil shows All. A multi-selection does not carry over to another tab.
    private func showPinboard(_ pinboardID: String?) {
        state.activePinboardID = pinboardID
        state.clearMultiSelection()
        reloadData()
    }

    private var filterChips: [(kind: ClipKind?, gif: Bool, chip: CapsulePillButton)] = []

    /// Moves the shared selection capsule to the selected chip with one spring, independent of the content swap.
    private func moveFilterIndicator(animated: Bool) {
        guard let selected = filterChips.first(where: { $0.chip.isSelected })?.chip else { return }
        filterStack.layoutSubtreeIfNeeded()
        let target = selected.convert(selected.bounds, to: filterIndicator.superview)
        guard target.width > 0 else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated, filterIndicatorPlaced, !reduce, let layer = filterIndicator.layer {
            let spring = CASpringAnimation(keyPath: "position")
            spring.fromValue = NSValue(point: layer.presentation()?.position ?? layer.position)
            spring.mass = 1
            spring.stiffness = 260
            spring.damping = 21
            spring.duration = spring.settlingDuration
            let size = CASpringAnimation(keyPath: "bounds.size")
            size.fromValue = NSValue(size: layer.presentation()?.bounds.size ?? layer.bounds.size)
            size.mass = 1
            size.stiffness = 260
            size.damping = 21
            size.duration = size.settlingDuration
            layer.add(spring, forKey: "indicatorMove")
            layer.add(size, forKey: "indicatorSize")
        }
        filterIndicator.frame = target
        filterIndicatorPlaced = true
    }

    /// Updates the existing chips in place so the selection can move without recreating the bar.
    private func updateFilterSelection() {
        for entry in filterChips {
            if entry.gif {
                entry.chip.isSelected = gifFilterActive
            } else if let kind = entry.kind {
                entry.chip.isSelected = (state.activeKindFilter == kind && !gifFilterActive)
            } else {
                entry.chip.isSelected = (state.activeKindFilter == nil && !gifFilterActive)
            }
        }
        moveFilterIndicator(animated: true)
        crossfadeCards()
    }

    /// Crossfades the card row after a filter change; the capsule spring runs on its own.
    private func crossfadeCards() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = cardStack.layer ?? { cardStack.wantsLayer = true; return cardStack.layer }() else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "filterCrossfade")
    }

    private func rebuildFilterChips() {
        filterStack.arrangedSubviews.forEach {
            filterStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        filterChips.removeAll()

        let allKind = CapsulePillButton(title: "All", fontSize: 10.5)
        allKind.isSelected = (state.activeKindFilter == nil && !gifFilterActive)
        allKind.onClick = { [weak self] in
            self?.gifFilterActive = false
            self?.state.activeKindFilter = nil
            self?.state.clearMultiSelection()
            self?.updateFilterSelection()
            self?.reloadData(rebuildingPinboards: false)
        }
        filterStack.addArrangedSubview(allKind)
        filterChips.append((nil, false, allKind))

        let filterKinds: [ClipKind] = [.code, .link, .image, .color, .file]
        for kind in filterKinds {
            let chip = CapsulePillButton(title: kind.displayName, accentHex: kind.accentHex, fontSize: 10.5)
            chip.isSelected = (state.activeKindFilter == kind && !gifFilterActive)
            chip.onClick = { [weak self] in
                guard let self else { return }
                self.gifFilterActive = false
                self.state.activeKindFilter = (self.state.activeKindFilter == kind) ? nil : kind
                self.state.clearMultiSelection()
                self.updateFilterSelection()
                self.reloadData(rebuildingPinboards: false)
            }
            filterStack.addArrangedSubview(chip)
            filterChips.append((kind, false, chip))
            if kind == .image {
                let gif = CapsulePillButton(title: "GIF", accentHex: ClipKind.image.accentHex, fontSize: 10.5)
                gif.isSelected = gifFilterActive
                gif.onClick = { [weak self] in
                    guard let self else { return }
                    self.gifFilterActive.toggle()
                    self.state.activeKindFilter = nil
                    self.state.clearMultiSelection()
                    self.updateFilterSelection()
                    self.reloadData(rebuildingPinboards: false)
                }
                filterStack.addArrangedSubview(gif)
                filterChips.append((nil, true, gif))
            }
        }
        filterChips.forEach { $0.chip.selectionDrawnExternally = true }
        DispatchQueue.main.async { [weak self] in self?.moveFilterIndicator(animated: false) }
    }

    private func rebuildCards() {
        // Reuse the slot views already in the row; only add or remove the difference in count.
        for slot in cardViews {
            park(slot)
        }
        while cardViews.count > clips.count {
            let slot = cardViews.removeLast()
            cardStack.removeArrangedSubview(slot)
            slot.removeFromSuperview()
        }

        emptyLabel.isHidden = !clips.isEmpty

        for item in clips.dropFirst(cardViews.count) {
            let slot = ClipCardSlotView(clipID: item.id)
            cardStack.addArrangedSubview(slot); slot.heightAnchor.constraint(equalTo: scrollView.heightAnchor, constant: -20).isActive = true
            cardViews.append(slot)
        }
        for (i, item) in clips.enumerated() {
            cardViews[i].clipID = item.id
        }
        cardStack.layoutSubtreeIfNeeded()
        realizeVisibleCards()
        trimCardCache()
    }

    private func index(of card: ClipCardView?) -> Int? {
        guard let card else { return nil }
        return cardViews.firstIndex { $0.card === card }
    }

    /// Returns the card for a slot, building or reusing it if the slot is empty.
    @discardableResult
    private func realize(_ index: Int) -> ClipCardView? {
        guard index >= 0, index < cardViews.count, index < clips.count else { return nil }
        let slot = cardViews[index]
        let item = clips[index]
        let masked = settingsProvider().maskSecretsInPreview
        if let card = slot.card, card.item == item {
            if card.index != index { card.updateIndex(index) }
            card.isSelected = isCardSelected(at: index)
            card.isMultiSelected = state.isMultiSelecting && state.selectedClipIDs.contains(item.id)
            return card
        }
        let card: ClipCardView
        let cachedHit = cardCache[item.id].map { $0.item == item && $0.masked == masked } ?? false
        if cachedHit, let cached = cardCache[item.id] {
            card = cached.card
            cardCache[item.id] = nil
            card.updateIndex(index)
            card.showsAddTitleAffordance = true
        } else {
            cardCache[item.id] = nil
            card = makeCard(item: item, index: index, maskSecrets: masked)
        }
        card.isSelected = isCardSelected(at: index)
        card.isMultiSelected = state.isMultiSelecting && state.selectedClipIDs.contains(item.id)
        slot.attach(card)
        card.setOnscreen(true)
        return card
    }

    private func isCardSelected(at index: Int) -> Bool {
        guard state.isMultiSelecting else { return index == state.selectedIndex }
        return index < clips.count && state.selectedClipIDs.contains(clips[index].id)
    }

    private func refreshSelectionHighlight() {
        for (i, slot) in cardViews.enumerated() {
            slot.card?.isSelected = isCardSelected(at: i)
            let multi = state.isMultiSelecting && i < clips.count && state.selectedClipIDs.contains(clips[i].id)
            slot.card?.isMultiSelected = multi
        }
    }

    /// The clips an action on `item` applies to: the multi-selection when the item is in it, else the item.
    private func actionTargets(for item: ClipItem) -> [ClipItem] {
        guard state.isMultiSelecting, state.selectedClipIDs.contains(item.id) else { return [item] }
        return selectedClips()
    }

    /// The multi-selection in display order, or the selected card.
    private func selectedClips() -> [ClipItem] {
        if state.isMultiSelecting {
            let chosen = Set(state.selectedClipIDs)
            return clips.filter { chosen.contains($0.id) }
        }
        return state.selectedIndex < clips.count ? [clips[state.selectedIndex]] : []
    }

    private func park(_ slot: ClipCardSlotView) {
        guard let card = slot.detach() else { return }
        card.setOnscreen(false)
        cardCache[slot.clipID] = (card.item, settingsProvider().maskSecretsInPreview, card)
    }

    /// Attaches cards to slots near the visible area and parks the rest.
    private func realizeVisibleCards() {
        let visible = scrollView.contentView.bounds
        let margin = ClipCardView.cardSize.width * 2
        let range = visible.insetBy(dx: -margin, dy: 0)
        for (i, slot) in cardViews.enumerated() {
            let frame = slot.frame
            let near = slot.frame.width == 0 || frame.intersects(range) || i == state.selectedIndex
            if near {
                realize(i)
                let onscreen = frame.intersects(visible.insetBy(dx: -ClipCardView.cardSize.width, dy: 0))
                slot.card?.setOnscreen(onscreen)
            } else if slot.card != nil {
                park(slot)
            }
        }
    }

    private var prewarmGeneration = 0

    /// Builds the cards a filter switch will show first, one filter per run-loop turn, so the first
    /// switch to each category reuses cached cards instead of building them while the user waits.
    func prewarmFilterCards() {
        prewarmGeneration += 1
        let generation = prewarmGeneration
        let filters: [(ClipKind?, Bool)] = [(nil, false), (.link, false), (.image, false), (.code, false), (nil, true), (.file, false), (.color, false)]
        let masked = settingsProvider().maskSecretsInPreview
        let search = state.searchQuery
        let pinboard = state.activePinboardID
        func step(_ n: Int) {
            guard generation == prewarmGeneration, isVisible, n < filters.count else { return }
            let (kind, gif) = filters[n]
            let query = ClipQuery(searchText: search, kind: kind, pinboardID: pinboard, gifOnly: gif, limit: 80)
            let items = visibleClips(matching: query)
            let ahead = visibleCardCapacity() + 2
            for (i, item) in items.prefix(ahead).enumerated() {
                if cardCache[item.id] == nil, !cardViews.contains(where: { $0.card?.item.id == item.id }) {
                    let card = makeCard(item: item, index: i, maskSecrets: masked)
                    cardCache[item.id] = (item, masked, card)
                }
            }
            DispatchQueue.main.async { step(n + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { step(0) }
    }

    /// How many cards fit in the visible width, plus the margin kept on each side.
    private func visibleCardCapacity() -> Int {
        let width = scrollView.contentView.bounds.width
        return Int(ceil(width / (ClipCardView.cardSize.width + 12))) + 4
    }

    private func trimCardCache() {
        let limit = 160
        guard cardCache.count > limit else { return }
        let live = Set(clips.map(\.id))
        for key in cardCache.keys where !live.contains(key) {
            cardCache[key] = nil
            if cardCache.count <= limit { break }
        }
    }

    func observeScrolling() {
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.realizeVisibleCards()
        }
    }

    /// Clips for the drawer query, hiding deletions that have not reached the database yet.
    private func visibleClips(matching query: ClipQuery) -> [ClipItem] {
        guard !pendingDeletedIDs.isEmpty else { return (try? store.fetchClips(query: query)) ?? [] }
        var widened = query
        widened.limit = query.limit + pendingDeletedIDs.count
        let fetched = (try? store.fetchClips(query: widened)) ?? []
        return Array(fetched.filter { !pendingDeletedIDs.contains($0.id) }.prefix(query.limit))
    }

    private func makeCard(item: ClipItem, index: Int, maskSecrets: Bool) -> ClipCardView {
        let card = ClipCardView(
            item: item,
            index: index,
            isSelected: index == state.selectedIndex,
            maskSecrets: maskSecrets
        )
        card.onEditImage = { [weak self] in self?.onEditImage?(item) }
        card.onOCRImage = { [weak self] in self?.onOCRImage?(item) }
        card.pinboardsProvider = { [weak self] in self?.pinboards ?? [] }
        card.onSelect = { [weak self, weak card] in
            guard let self, let index = self.index(of: card) else { return }
            self.selectCard(at: index)
        }
        card.onOpen = { [weak self] in
            self?.openItem(item)
        }
        card.onOpenWith = { [weak self] appURL in
            self?.openItem(item, withApplicationAt: appURL)
        }
        card.onAddToPasteQueue = { [weak self] in
            guard let self else { return }
            self.onAddToPasteQueue?(self.actionTargets(for: item))
        }
        card.onCopy = { [weak self, weak card] in
            guard let self else { return }
            if self.copyClips(self.actionTargets(for: item)) { card?.showCopied() }
        }
        card.onPaste = { [weak self] plain in
            guard let self else { return }
            self.pasteClips(self.actionTargets(for: item), plainText: plain)
        }
        card.actionTargetsProvider = { [weak self] in
            self?.actionTargets(for: item) ?? [item]
        }
        card.onToggleSelect = { [weak self, weak card] in
            guard let self, let index = self.index(of: card) else { return }
            self.state.toggleSelection(clipID: item.id, at: index, allIDs: self.clips.map(\.id))
            self.focusSelectedCard()
        }
        card.onExtendSelect = { [weak self, weak card] in
            guard let self, let index = self.index(of: card) else { return }
            self.state.selectRange(to: index, allIDs: self.clips.map(\.id))
            self.focusSelectedCard()
        }
        card.activePinboardProvider = { [weak self] in
            self?.state.activePinboardID
        }
        card.onMoveInPinboard = { [weak self] delta in
            guard let self, let index = self.clips.firstIndex(where: { $0.id == item.id }) else { return }
            let neighbor = index + delta
            guard neighbor >= 0, neighbor < self.clips.count else { return }
            self.movePinnedClip(item.id, toPositionOf: self.clips[neighbor].id)
        }
        card.onMoveToPinboard = { [weak self] targetID in
            guard let self else { return }
            self.moveClips(self.actionTargets(for: item), toPinboard: targetID)
        }
        card.onPreview = { [weak self, weak card] in
            guard let self, let index = self.index(of: card) else { return }
            self.selectCard(at: index)
            self.togglePreviewForSelected()
        }
        card.onTransform = { [weak self, weak card] in
            guard let self, let index = self.index(of: card) else { return }
            self.selectCard(at: index)
            self.toggleTransformsForSelected()
        }
        card.onDelete = { [weak self] in
            guard let self else { return }
            self.deleteClips(ids: self.actionTargets(for: item).map(\.id))
        }
        card.showsAddTitleAffordance = true
        card.onEditLabels = { [weak self, weak card] in
            guard let self, let card, let index = self.index(of: card) else { return }
            self.selectCard(at: index)
            self.editLabels(item, anchoredTo: card)
        }
        card.onSaveTitle = { [weak self] title in
            self?.saveLabels(clipID: item.id, title: title, keywords: item.keywords)
        }
        card.locationBadge = locationBadgeText(for: item)
        let isNarrowed = !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasActiveSearchFilters || state.activeKindFilter != nil || gifFilterActive
        card.onJumpToOriginal = isNarrowed ? { [weak self] in self?.jumpToOriginal(item) } : nil
        card.onClearLabels = { [weak self] in
            self?.saveLabels(clipID: item.id, title: nil, keywords: [])
        }
        card.onEditContent = { [weak self, weak card] in
            guard let self, let card, let index = self.index(of: card) else { return }
            self.selectCard(at: index)
            self.editContent(item)
        }
        card.includesRichTextOnDrag = { [weak self] in
            !(self?.settingsProvider().pastePlainTextByDefault ?? false)
        }
        card.onTogglePinboard = { [weak self] boardID in
            guard let self else { return }
            let targets = self.actionTargets(for: item)
            if targets.count > 1 {
                self.togglePinboard(boardID, for: targets)
            } else if item.pinboardIDs.contains(boardID) {
                try? self.store.remove(clipID: item.id, fromPinboard: boardID)
                self.reloadData()
            } else {
                try? self.store.assign(clipID: item.id, toPinboard: boardID)
                self.reloadData()
            }
        }
        card.dragDelegate = self
        return card
    }

    private func editLabels(_ item: ClipItem, anchoredTo card: NSView) {
        previewController.dismiss()
        transformController.dismiss()
        labelsEditor.show(for: item, anchoredTo: card) { [weak self] title, keywords in
            self?.saveLabels(clipID: item.id, title: title, keywords: keywords)
        }
    }

    /// Writes labels off the main thread; a failure shows a toast and leaves the drawer as it was.
    /// A change is recorded for undo with the labels read from the store just before the write.
    private func saveLabels(clipID: String, title: String?, keywords: [String]) {
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failure: String?
            var undoEntry: ClipUndoEntry?
            do {
                let previous = try store.getClip(id: clipID)
                try store.setLabels(clipID: clipID, customTitle: title, keywords: keywords)
                if let previous,
                   ClipLabels.normalizedTitle(previous.customTitle) != ClipLabels.normalizedTitle(title)
                    || ClipLabels.normalize(previous.keywords) != ClipLabels.normalize(keywords) {
                    undoEntry = .editLabels(clipID: clipID, previousTitle: previous.customTitle, previousKeywords: previous.keywords)
                }
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            let recordedEntry = undoEntry
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    FloatingToast.show("Couldn't save title: \(failure)")
                } else {
                    if let recordedEntry { self.recordUndo(recordedEntry) }
                    self.reloadData(keepingSelectionOn: clipID)
                }
            }
        }
    }

    // MARK: - Multi-selection and pinboard actions

    /// Highlights the selection after ⌘-click, ⇧-click or ⇧←/⇧→ and scrolls its focused card into view.
    private func focusSelectedCard() {
        cardWantsPreviewOnSpace = true
        panel.makeFirstResponder(panel)
        refreshSelectionHighlight()
        let index = state.selectedIndex
        guard index < cardViews.count else { return }
        cardViews[index].scrollToVisible(cardViews[index].bounds.insetBy(dx: -24, dy: 0))
        realizeVisibleCards()
    }

    /// Removes every target from the pinboard when all are in it, otherwise adds the missing ones.
    private func togglePinboard(_ boardID: String, for targets: [ClipItem]) {
        do {
            if targets.allSatisfy({ $0.pinboardIDs.contains(boardID) }) {
                try store.bulkRemove(clipIDs: targets.map(\.id), fromPinboard: boardID)
            } else {
                try store.bulkAssign(clipIDs: targets.filter { !$0.pinboardIDs.contains(boardID) }.map(\.id), toPinboard: boardID)
            }
        } catch {
            FloatingToast.show("Couldn't update pinboard: \(error.localizedDescription)")
        }
        reloadData()
    }

    /// Moves items of the open pinboard to the front of another pinboard, keeping their order.
    private func moveClips(_ targets: [ClipItem], toPinboard targetID: String) {
        guard let sourceID = state.activePinboardID else { return }
        do {
            for item in targets.reversed() {
                try store.moveClip(id: item.id, fromPinboard: sourceID, toPinboard: targetID)
            }
        } catch {
            FloatingToast.show("Couldn't move to pinboard: \(error.localizedDescription)")
        }
        reloadData()
    }

    /// Puts a pinned clip where `targetID` is in the open pinboard. Positions count every item in the
    /// pinboard, including ones a search or filter hides, so the target's full-order index is used.
    @discardableResult
    private func movePinnedClip(_ clipID: String, toPositionOf targetID: String) -> Bool {
        guard let boardID = state.activePinboardID, clipID != targetID else { return false }
        let order = ((try? store.fetchClips(query: ClipQuery(pinboardID: boardID, limit: Int(Int32.max)))) ?? []).map(\.id)
        guard let toIndex = order.firstIndex(of: targetID) else { return false }
        do {
            try store.reorderPinboardClip(clipID: clipID, inPinboard: boardID, toIndex: toIndex)
        } catch {
            FloatingToast.show("Couldn't reorder: \(error.localizedDescription)")
            return false
        }
        reloadData(keepingSelectionOn: clipID)
        return true
    }

    // MARK: - Create and edit content

    private func createClip() {
        let editor = ClipEditorWindowController(store: store, mode: .create(pinboardID: state.activePinboardID))
        editor.onSaved = { [weak self] clipID, pinboardID, undo in
            self?.finishContentEdit(clipID: clipID, pinboardID: pinboardID, undo: undo)
        }
        editor.onClose = { [weak self, weak editor] in self?.contentEditorClosed(editor) }
        presentContentEditor(editor, show: editor.present)
    }

    /// Opens the color editor for color clips and the clip editor for text, code and links.
    private func editContent(_ item: ClipItem) {
        guard item.isContentEditable else { return }
        if item.kind == .color {
            let editor = ColorEditorWindowController(store: store, item: item)
            editor.onSaved = { [weak self] clipID, undo in
                self?.finishContentEdit(clipID: clipID, pinboardID: item.pinboardIDs.first, undo: undo)
            }
            editor.onClose = { [weak self, weak editor] in self?.contentEditorClosed(editor) }
            presentContentEditor(editor, show: editor.present)
        } else {
            let editor = ClipEditorWindowController(store: store, mode: .edit(item))
            editor.onSaved = { [weak self] clipID, _, undo in
                self?.finishContentEdit(clipID: clipID, pinboardID: item.pinboardIDs.first, undo: undo)
            }
            editor.onClose = { [weak self, weak editor] in self?.contentEditorClosed(editor) }
            presentContentEditor(editor, show: editor.present)
        }
    }

    /// The drawer panel floats above normal windows, so it steps aside while an editor is open.
    private func presentContentEditor(_ editor: NSWindowController, show: () -> Void) {
        let previous = contentEditor
        contentEditor = nil
        previous?.close()
        labelsEditor.dismiss()
        dismiss(animated: false)
        contentEditor = editor
        show()
    }

    private func finishContentEdit(clipID: String, pinboardID: String?, undo: ClipUndoEntry?) {
        if let undo { recordUndo(undo) }
        if !isVisible { show() }
        revealRestoredClip(clipID, pinboardID: pinboardID)
    }

    private func contentEditorClosed(_ editor: NSWindowController?) {
        guard let editor, contentEditor === editor else { return }
        contentEditor = nil
        if !isVisible { show() }
    }

    // MARK: - Undo

    private func recordUndo(_ entry: ClipUndoEntry) {
        undoHistory.record(entry)
        refreshUndoButton()
    }

    private func refreshUndoButton() {
        let available = undoHistory.canUndo
        undoButton.toolTip = undoHistory.lastSummary.map { "Undo \($0) (⌘Z)" } ?? "Undo (⌘Z)"
        guard undoButton.isHidden == available else { return }
        undoButton.isHidden = !available
        guard available, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = undoButton.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "undoAppear")
    }

    /// Reverts the latest deletion or label edit. Runs on the delete queue, after any delete still in flight.
    private func performUndo() {
        guard let entry = undoHistory.pop() else { return }
        refreshUndoButton()
        let store = self.store
        deleteQueue.async { [weak self] in
            let outcome: Result<(clipID: String, pinboardID: String?), Error>
            do {
                switch entry {
                case .deleteClips(let snapshots):
                    try store.restoreClips(snapshots)
                    outcome = .success((clipID: snapshots.first?.item.id ?? "", pinboardID: snapshots.first?.pinboardIDs.first))
                case .editLabels(let clipID, let previousTitle, let previousKeywords):
                    guard try store.getClip(id: clipID) != nil else { throw ClipRestoreError.clipMissing }
                    try store.setLabels(clipID: clipID, customTitle: previousTitle, keywords: previousKeywords)
                    outcome = .success((clipID: clipID, pinboardID: nil))
                case .editContent(let previous):
                    try store.restoreClipContent(previous)
                    outcome = .success((clipID: previous.id, pinboardID: previous.pinboardIDs.first))
                }
            } catch {
                outcome = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                // A restored clip uses its media again, so this only deletes files of a failed restore.
                self.undoHistory.discard(entry)
                switch outcome {
                case .success(let restored):
                    self.revealRestoredClip(restored.clipID, pinboardID: restored.pinboardID)
                case .failure(let error):
                    FloatingToast.show("Could not undo: \(error.localizedDescription)")
                    self.reloadData()
                }
            }
        }
    }

    /// Shows and selects the restored clip, switching to its pinboard when the current view hides it.
    private func revealRestoredClip(_ clipID: String, pinboardID: String?) {
        reloadData(keepingSelectionOn: clipID)
        if !clips.contains(where: { $0.id == clipID }), let pinboardID, pinboardID != state.activePinboardID {
            state.activePinboardID = pinboardID
            reloadData(keepingSelectionOn: clipID)
        }
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        selectCard(at: index)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, index < cardViews.count else { return }
        let slot = cardViews[index]
        slot.wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        slot.layer?.add(fade, forKey: "undoReveal")
    }

    /// Removes clips from the drawer immediately, then deletes them from the database in the background
    /// as one undo entry.
    private func deleteClips(ids: [String]) {
        let removedIndices = ids.compactMap { id in clips.firstIndex(where: { $0.id == id }) }.sorted()
        guard !removedIndices.isEmpty else { return }
        let removedIDs = removedIndices.map { clips[$0].id }
        state.clearMultiSelection()
        guard let lastRemoved = removedIndices.last, lastRemoved < cardViews.count else {
            pendingDeletedIDs.formUnion(removedIDs)
            reloadData()
            scheduleDelete(ids: removedIDs)
            return
        }

        let removedCards = removedIndices.map { cardViews[$0] }
        removedIndices.forEach { realize($0) }
        var previousFrames: [ObjectIdentifier: NSRect] = [:]
        for card in cardViews where !removedCards.contains(where: { $0 === card }) {
            previousFrames[ObjectIdentifier(card)] = card.frame
        }

        for index in removedIndices.reversed() {
            clips.remove(at: index)
            cardViews.remove(at: index)
            state.removeItem(at: index)
        }
        pendingDeletedIDs.formUnion(removedIDs)

        // The drawer shows at most 80 clips; deleting one can reveal the next clip in history.
        let query = ClipQuery(
            searchText: state.searchQuery,
            kind: state.activeKindFilter,
            pinboardID: state.activePinboardID,
            gifOnly: gifFilterActive,
            limit: 80
        )
        let refreshed = visibleClips(matching: query)
        guard refreshed.prefix(clips.count).map(\.id) == clips.map(\.id) else {
            // The stored list no longer matches what is on screen; fall back to a full reload.
            reloadData()
            scheduleDelete(ids: removedIDs)
            return
        }
        for item in refreshed.dropFirst(clips.count) {
            let slot = ClipCardSlotView(clipID: item.id)
            clips.append(item)
            cardStack.addArrangedSubview(slot); slot.heightAnchor.constraint(equalTo: scrollView.heightAnchor, constant: -20).isActive = true
            cardViews.append(slot)
        }
        state.setItemsCount(clips.count)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let host = cardStack.superview
        let ghosts = removedCards.map { card in
            (card: card, frame: host.map { cardStack.convert(card.frame, to: $0) } ?? card.frame)
        }
        for card in removedCards {
            cardStack.removeArrangedSubview(card)
            card.removeFromSuperview()
        }

        for (i, slot) in cardViews.enumerated() {
            slot.card?.updateIndex(i)
        }
        refreshSelectionHighlight()
        realizeVisibleCards()
        countLabel.stringValue = "\(clips.count)"
        emptyLabel.isHidden = !clips.isEmpty

        cardStack.superview?.layoutSubtreeIfNeeded()
        if !reduceMotion {
            if let host {
                for ghost in ghosts {
                    let removedCard = ghost.card
                    removedCard.translatesAutoresizingMaskIntoConstraints = true
                    removedCard.frame = ghost.frame
                    removedCard.alphaValue = 1
                    host.addSubview(removedCard)
                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration = 0.12
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        removedCard.animator().alphaValue = 0
                    }, completionHandler: {
                        removedCard.removeFromSuperview()
                        removedCard.alphaValue = 1
                    })
                }
            }
            for card in cardViews {
                guard let old = previousFrames[ObjectIdentifier(card)], let layer = card.layer else { continue }
                let dx = old.minX - card.frame.minX
                guard abs(dx) > 0.5 else { continue }
                let slide = CABasicAnimation(keyPath: "transform.translation.x")
                slide.fromValue = dx
                slide.toValue = 0
                slide.duration = 0.12
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(slide, forKey: "deleteSlide")
            }
        }

        if state.selectedIndex < cardViews.count {
            let selected = cardViews[state.selectedIndex]
            selected.scrollToVisible(selected.bounds.insetBy(dx: -24, dy: 0))
        }

        scheduleDelete(ids: removedIDs)
    }

    /// Deletes in the background after reading each full clip and its pinboards, so the deletes can be
    /// undone together. Clips that fail to delete stay out of the undo entry.
    private func scheduleDelete(ids: [String]) {
        deleteQueue.async { [store, weak self] in
            var snapshots: [DeletedClipSnapshot] = []
            var anyFailed = false
            for id in ids {
                let snapshot = (try? store.getClip(id: id)).map { DeletedClipSnapshot(item: $0, pinboardIDs: $0.pinboardIDs) }
                if (try? store.deleteClip(id: id)) != nil {
                    if let snapshot { snapshots.append(snapshot) }
                } else {
                    anyFailed = true
                }
            }
            let deleted = snapshots
            DispatchQueue.main.async {
                guard let self else { return }
                self.pendingDeletedIDs.subtract(ids)
                if !deleted.isEmpty { self.recordUndo(.deleteClips(deleted)) }
                if anyFailed { self.reloadData() }
            }
        }
    }

    private func selectCard(at index: Int) {
        cardWantsPreviewOnSpace = true
        panel.makeFirstResponder(panel)
        state.select(index: index)
        if index < clips.count {
            state.setSingleSelection(index: index, clipID: clips[index].id)
        } else {
            state.clearMultiSelection()
        }
        refreshSelectionHighlight()
        if index < cardViews.count {
            cardViews[index].scrollToVisible(cardViews[index].bounds.insetBy(dx: -24, dy: 0))
            realizeVisibleCards()
            realize(index)?.isSelected = true
        }
    }

    // MARK: - Paste Execution

    private func pasteItem(_ item: ClipItem, plainText: Bool) {
        let plain = plainText || settingsProvider().pastePlainTextByDefault
        copyItem(item, plainText: plain)
        deliverPasteboard(plainText: plain)
    }

    private func pasteClips(_ items: [ClipItem], plainText: Bool) {
        let plain = plainText || settingsProvider().pastePlainTextByDefault
        guard writeClips(items, plainText: plain) else { return }
        deliverPasteboard(plainText: plain)
    }

    /// Returns false when there was nothing to copy.
    @discardableResult
    private func copyClips(_ items: [ClipItem]) -> Bool {
        writeClips(items, plainText: false)
    }

    /// Writes one clip as usual, or several following `BulkPastePlanner`.
    private func writeClips(_ items: [ClipItem], plainText: Bool) -> Bool {
        switch BulkPastePlanner.plan(for: items) {
        case .empty:
            return false
        case .single(let item):
            copyItem(item, plainText: plainText)
        case .joinedText(let text, let notice):
            if let notice { FloatingToast.show(notice) }
            let textual = items.filter { $0.kind != .image && $0.kind != .file }
            let includesRichText = !plainText && !settingsProvider().pastePlainTextByDefault
            let rtf = includesRichText ? Self.combinedRTF(textual) : nil
            let pb = NSPasteboard.general
            monitor.suppressNextCapture()
            pb.clearContents()
            if let rtf {
                let pbItem = NSPasteboardItem()
                pbItem.setString(text, forType: .string)
                pbItem.setData(rtf, forType: .rtf)
                pb.writeObjects([pbItem])
            } else {
                pb.setString(text, forType: .string)
            }
        case .separateMedia(let media):
            let pb = NSPasteboard.general
            monitor.suppressNextCapture()
            pb.clearContents()
            let writers = media.flatMap { DragWriters.pasteboardItems(for: DragPayloadBuilder.payload(for: $0, includeRichText: false)) }
            pb.writeObjects(writers)
        }
        return true
    }

    /// One RTF document of every clip separated by newlines, or nil unless every clip has stored RTF.
    private static func combinedRTF(_ items: [ClipItem]) -> Data? {
        let combined = NSMutableAttributedString()
        for (index, item) in items.enumerated() {
            guard let data = item.rtfData,
                  let part = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
            if index > 0 { combined.append(NSAttributedString(string: "\n")) }
            combined.append(part)
        }
        return combined.rtf(from: NSRange(location: 0, length: combined.length), documentAttributes: [:])
    }

    /// Every paste gesture (Return, double-click, numbered paste, menus, transforms) goes through the paste destination setting.
    private func deliverPasteboard(plainText: Bool) {
        switch PasteRouter.outcome(destination: settingsProvider().pasteDestination, plainText: plainText, accessibilityTrusted: AXIsProcessTrusted()) {
        case .copyOnly(let toast):
            dismiss()
            FloatingToast.show(toast)
        case .pasteIntoPreviousApp, .activatePreviousApp:
            finishPasteIntoPreviousApp()
        }
    }

    /// Plain-text copies, and every copy while "paste plain text by default" is on, carry only the string.
    private func copyItem(_ item: ClipItem, plainText: Bool = false) {
        let pb = NSPasteboard.general
        monitor.suppressNextCapture()
        pb.clearContents()
        let includesRichText = !plainText && !settingsProvider().pastePlainTextByDefault

        if !plainText, item.kind == .image, item.imagePath != nil {
            DragWriters.write(DragPayloadBuilder.payload(for: item), to: pb)
        } else if !plainText, item.kind == .file, !item.filePaths.isEmpty {
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            pb.writeObjects(urls)
        } else if includesRichText, item.hasRichFormatting, item.kind != .color {
            let plain = DragPayload.Representation(type: NSPasteboard.PasteboardType.string.rawValue, value: .string(item.textContent))
            let payload = DragPayload(items: [[plain] + DragPayloadBuilder.richTextRepresentations(for: item)])
            pb.writeObjects(DragWriters.pasteboardItems(for: payload))
        } else {
            pb.setString(item.textContent, forType: .string)
        }
    }

    private func openItem(_ item: ClipItem) {
        switch ClipOpenTarget.resolve(for: item) {
        case .url(let url), .file(let url):
            dismiss()
            if !NSWorkspace.shared.open(url) { FloatingToast.show("Could not open item") }
        case .missingFile(let path):
            FloatingToast.show("File not found: \((path as NSString).lastPathComponent)")
        case .unsupported:
            break
        }
    }

    private func openItem(_ item: ClipItem, withApplicationAt appURL: URL) {
        let resolution = ClipOpenTarget.resolve(for: item)
        guard let url = resolution.openableURL else {
            if case .missingFile(let path) = resolution { FloatingToast.show("File not found: \((path as NSString).lastPathComponent)") }
            return
        }
        dismiss()
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil { FloatingToast.show("Could not open item with \(FileManager.default.displayName(atPath: appURL.path))") }
        }
    }

    private func pasteString(_ text: String) {
        let pb = NSPasteboard.general
        monitor.suppressNextCapture()
        pb.clearContents()
        pb.setString(text, forType: .string)
        deliverPasteboard(plainText: false)
    }

    private func finishPasteIntoPreviousApp() {
        let targetApp = previousApp
        dismiss()
        targetApp?.activate(options: [])

        guard AXIsProcessTrusted() else {
            FloatingToast.show(PasteRouter.accessibilityToast)
            return
        }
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

    public func controlTextDidBeginEditing(_ obj: Notification) {
        updateSuggestions()
    }

    public func controlTextDidChange(_ obj: Notification) {
        state.searchQuery = searchField.stringValue
        cardWantsPreviewOnSpace = false
        clearSearchBtn.isHidden = state.searchQuery.isEmpty
        updateSuggestions()
        reloadData()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        suggestionsView.update(entries: [])
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if !suggestionsView.isHidden {
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                suggestionsView.moveSelection(delta: 1)
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                suggestionsView.moveSelection(delta: -1)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
               let entry = suggestionsView.selectedEntry {
                applySuggestion(entry)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                suggestionsView.update(entries: [])
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            recordRecentSearch(searchField.stringValue)
        }
        return false
    }


    private func shortcutContext() -> ShortcutContext {
        let editor = searchField.currentEditor() as? NSTextView
        return ShortcutContext(
            searchIsEmpty: state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            searchIsEditing: panel.firstResponder == searchField.currentEditor(),
            searchHasSelection: panel.firstResponder === editor && (editor?.selectedRange().length ?? 0) > 0,
            hasMarkedText: editor?.hasMarkedText() ?? false,
            previewVisible: previewController.isVisible,
            transformVisible: transformController.isVisible,
            cardSelectedForPreview: cardWantsPreviewOnSpace
        )
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if pinboardEditor.isShown && event.keyCode != 53 {
            return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let action = ShortcutDispatcher.action(
            keyCode: event.keyCode,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control),
            context: shortcutContext(),
            config: settingsProvider().drawerShortcutConfig
        )
        switch action {
        case .none:
            return false
        case .escape:
            if pinboardEditor.isShown {
                pinboardEditor.close()
            } else if transformController.isVisible {
                transformController.dismiss()
            } else if previewController.isVisible {
                previewController.dismiss()
            } else if state.isMultiSelecting {
                selectCard(at: state.selectedIndex)
            } else if !suggestionsView.isHidden {
                suggestionsView.update(entries: [])
            } else if !state.searchQuery.isEmpty {
                setSearchQuery("")
            } else if hasActiveSearchFilters {
                clearAllSearchFilters()
            } else {
                dismiss()
            }
            return true
        case .openLink:
            guard state.selectedIndex < clips.count, ClipOpenTarget.resolve(for: clips[state.selectedIndex]) != .unsupported else { return false }
            openItem(clips[state.selectedIndex])
            return true
        case .copyClip:
            guard copyClips(selectedClips()) else { return true }
            realize(state.selectedIndex)?.showCopied()
            return true
        case .paste, .pastePlain:
            if transformController.isVisible && action == .paste {
                transformController.applySelected()
                return true
            }
            pasteClips(selectedClips(), plainText: action == .pastePlain)
            return true
        case .quickPaste(let index), .quickPastePlain(let index):
            guard index < clips.count else { return true }
            selectCard(at: index)
            pasteItem(clips[index], plainText: action == .quickPastePlain(index))
            return true
        case .preview:
            togglePreviewForSelected()
            return true
        case .transform:
            toggleTransformsForSelected()
            return true
        case .editLabels:
            guard state.selectedIndex < clips.count, state.selectedIndex < cardViews.count else { return true }
            let slot = cardViews[state.selectedIndex]
            slot.scrollToVisible(slot.bounds.insetBy(dx: -24, dy: 0))
            let card: NSView = realize(state.selectedIndex) ?? slot
            editLabels(clips[state.selectedIndex], anchoredTo: card)
            return true
        case .createItem:
            createClip()
            return true
        case .editItem:
            guard state.selectedIndex < clips.count, clips[state.selectedIndex].isContentEditable else { return false }
            editContent(clips[state.selectedIndex])
            return true
        case .deleteClip:
            deleteClips(ids: selectedClips().map(\.id))
            return true
        case .undo:
            guard undoHistory.canUndo else { return false }
            performUndo()
            return true
        case .extendSelectionLeft, .extendSelectionRight:
            state.extendSelection(delta: action == .extendSelectionLeft ? -1 : 1, allIDs: clips.map(\.id))
            focusSelectedCard()
            return true
        case .selectAll:
            guard !clips.isEmpty else { return true }
            state.selectAll(allIDs: clips.map(\.id))
            focusSelectedCard()
            return true
        case .createPinboard:
            // The prompt runs a modal alert; start it after this key event finishes.
            DispatchQueue.main.async { [weak self] in self?.promptNewPinboard() }
            return true
        case .moveLeft:
            selectCard(at: state.moveSelection(delta: -1))
            return true
        case .moveRight:
            selectCard(at: state.moveSelection(delta: 1))
            return true
        case .moveFirst:
            state.selectFirst()
            selectCard(at: state.selectedIndex)
            return true
        case .moveLast:
            state.selectLast()
            selectCard(at: state.selectedIndex)
            return true
        case .previousPinboard:
            cyclePinboard(delta: -1)
            return true
        case .nextPinboard:
            cyclePinboard(delta: 1)
            return true
        case .transformUp:
            transformController.moveSelection(delta: -1)
            return true
        case .transformDown:
            transformController.moveSelection(delta: 1)
            return true
        case .focusSearch:
            focusSearchField()
            return true
        case .toggleSearchFocus:
            toggleSearchFocus()
            return true
        case .jumpToOriginal:
            guard state.selectedIndex < clips.count else { return true }
            jumpToOriginal(clips[state.selectedIndex])
            return true
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard shouldHandleKey(event) else { return false }
        if handleShortcut(event) { return true }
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

        // Left / Right arrows. ⌘← / ⌘→ belong to the search caret when ShortcutDispatcher declines them.
        if event.keyCode == 123 && !mods.contains(.command) {
            let next = state.moveSelection(delta: -1)
            selectCard(at: next)
            return true
        }
        if event.keyCode == 124 && !mods.contains(.command) {
            let next = state.moveSelection(delta: 1)
            selectCard(at: next)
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

        // Forward Delete or Cmd+Backspace -> delete selected clip
        if (event.keyCode == 117) || (mods == .command && event.keyCode == 51) {
            deleteClips(ids: selectedClips().map(\.id))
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

    private func shouldHandleKey(_ event: NSEvent) -> Bool {
        let responder = event.window?.firstResponder
        let editor = searchField.currentEditor()
        let isSearchEditor = responder === editor || ((responder as? NSTextView)?.delegate as AnyObject?) === searchField
        let foreignTextInput = (responder is NSText || responder is NSTextField) && responder !== searchField && !isSearchEditor
        return DrawerKeyGuard.shouldHandle(
            eventWindowIsDrawer: event.window === panel,
            modalActive: NSApp.modalWindow != nil,
            drawerVisible: isVisible && panel.isVisible,
            drawerIsKey: panel.isKeyWindow,
            foreignTextInputFocused: foreignTextInput
        )
    }

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // ⌘A in an empty search selects every card rather than the empty search text.
            if event.window === self.panel, event.keyCode == 0, self.shouldHandleKey(event), self.handleShortcut(event) {
                return nil
            }
            if let text = NSApp.keyWindow?.firstResponder as? NSTextView,
               event.window === NSApp.keyWindow,
               (event.window === self.panel || event.window === self.previewController.keyPanel) {
                let action = TextShortcutRouter.action(keyCode: event.keyCode, commandOnly: event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, textViewFocused: true, selectionLength: text.selectedRange().length)
                switch action {
                case .copySelection: text.copy(nil); self.monitor.captureTextViewCopy(); return nil
                case .selectAll: text.selectAll(nil); return nil
                case .existing: break
                }
            }
            guard self.shouldHandleKey(event) else { return event }
            return self.handleShortcut(event) ? nil : event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible, !self.isDraggingCard else { return }
            let loc = NSEvent.mouseLocation
            if !self.panel.frame.contains(loc) &&
                !self.previewController.contains(loc) &&
                !self.transformController.contains(loc) &&
                !(self.pinboardEditor.isShown && self.pinboardEditor.windowFrame.contains(loc)) &&
                !(self.labelsEditor.isShown && self.labelsEditor.windowFrame.contains(loc)) {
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


    private func showPinboardMenu(for board: Pinboard, from view: NSView, event: NSEvent) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let rename = NSMenuItem(title: "Rename", action: #selector(renamePinboardFromMenu(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = board.id
        menu.addItem(rename)

        let boards = (try? store.listPinboards()) ?? []
        let index = boards.firstIndex(where: { $0.id == board.id }) ?? 0
        let left = NSMenuItem(title: "Move Left", action: #selector(movePinboardLeft(_:)), keyEquivalent: "")
        left.target = self
        left.representedObject = board.id
        left.isEnabled = index > 0
        menu.addItem(left)
        let right = NSMenuItem(title: "Move Right", action: #selector(movePinboardRight(_:)), keyEquivalent: "")
        right.target = self
        right.representedObject = board.id
        right.isEnabled = index < boards.count - 1
        menu.addItem(right)

        let colorItem = NSMenuItem(title: "Change Color", action: nil, keyEquivalent: "")
        let colors = NSMenu()
        for hex in PinboardEditorController.palette {
            let item = NSMenuItem(title: hex, action: #selector(changePinboardColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [board.id, hex]
            item.state = board.colorHex.caseInsensitiveCompare(hex) == .orderedSame ? .on : .off
            colors.addItem(item)
        }
        colorItem.submenu = colors
        menu.addItem(colorItem)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: "Delete Pinboard", action: #selector(deletePinboardFromMenu(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = board.id
        menu.addItem(delete)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func renamePinboardFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let board = (try? store.listPinboards())?.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Pinboard"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.stringValue = board.name
        alert.accessoryView = input
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                try? store.renamePinboard(id: id, name: name)
                reloadData()
            }
        }
    }

    @objc private func movePinboardLeft(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? store.movePinboard(id: id, by: -1)
        reloadData()
    }

    @objc private func movePinboardRight(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? store.movePinboard(id: id, by: 1)
        reloadData()
    }

    @objc private func changePinboardColor(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        try? store.setPinboardColor(id: pair[0], colorHex: pair[1])
        reloadData()
    }

    @objc private func deletePinboardFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? store.deletePinboard(id: id)
        if state.activePinboardID == id {
            showPinboard(nil)
        } else {
            reloadData()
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
                    showPinboard(created.id)
                }
            }
        }
    }
}


// MARK: - Card drag-out

extension DrawerPanelController: ClipDragDelegate {
    public func cardDragWillBegin(_ card: ClipCardView) {
        isDraggingCard = true
        dragLeftDrawer = false
        previewController.dismiss()
        transformController.dismiss()
    }

    public func cardDragMoved(_ card: ClipCardView, to screenPoint: NSPoint) {
        let outside = !panel.frame.insetBy(dx: -4, dy: -4).contains(screenPoint)
        guard outside != dragLeftDrawer else { return }
        dragLeftDrawer = outside
        setDrawerFadedForDrag(outside)
    }

    public func cardDragEnded(_ card: ClipCardView, at screenPoint: NSPoint, operation: NSDragOperation) {
        isDraggingCard = false
        let droppedOutside = !panel.frame.insetBy(dx: -4, dy: -4).contains(screenPoint)
        dragLeftDrawer = false
        if droppedOutside && !operation.isEmpty {
            // External drop succeeded: get the drawer out of the way.
            setDrawerFadedForDrag(false, animated: false)
            dismiss()
        } else {
            // Cancelled, dropped back inside, or pinned onto a pinboard: settle back.
            setDrawerFadedForDrag(false)
        }
    }

    private func setDrawerFadedForDrag(_ faded: Bool, animated: Bool = true) {
        guard let layer = glassView.layer else { return }
        panel.ignoresMouseEvents = faded
        let target: Float = faded ? 0.3 : 1.0
        layer.removeAnimation(forKey: "dragFade")
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
            fade.toValue = target
            fade.duration = 0.18
            layer.add(fade, forKey: "dragFade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
    }
}

// MARK: - Drop-in (external content and pinboard assignment)

extension DrawerPanelController: DrawerDropDelegate {
    func drawerDropTargetPinboard(forPill pillPinboardID: String?) -> String? {
        pillPinboardID ?? state.activePinboardID
    }

    func drawerReorderDrop(clipID: String, at windowPoint: NSPoint) -> Bool {
        guard state.activePinboardID != nil, clips.contains(where: { $0.id == clipID }),
              let target = cardViews.firstIndex(where: { $0.convert($0.bounds, to: nil).contains(windowPoint) }),
              target < clips.count else { return false }
        return movePinnedClip(clipID, toPositionOf: clips[target].id)
    }

    func drawerPerformDrop(_ contents: DropContents, pinboardID: String?) -> Bool {
        if let clipID = contents.clipID {
            guard let pinboardID else { return false }
            try? store.assign(clipID: clipID, toPinboard: pinboardID)
            reloadData()
            return true
        }

        let importer = ClipImporter(
            store: store,
            mediaDirectory: ClipdeckPaths.mediaDirectory,
            thumbnail: { ClipboardMonitor.makeThumbnailPNG(fromData: $0, maxDimension: 480) }
        )
        var imported: [ClipItem] = []
        do {
            if !contents.fileURLs.isEmpty {
                imported = try importer.importFiles(contents.fileURLs, pinboardID: pinboardID, sourceName: "Dropped")
            } else if let data = contents.imageData {
                if let clip = try importer.importImageData(data, pinboardID: pinboardID, sourceName: "Dropped") {
                    imported = [clip]
                }
            } else if let text = contents.text {
                if let clip = try importer.importText(text, pinboardID: pinboardID, sourceName: "Dropped") {
                    imported = [clip]
                }
            }
            let settings = settingsProvider()
            try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
        } catch {
            NSLog("Clipdeck drop import error: %@", error.localizedDescription)
        }
        reloadData()
        return !imported.isEmpty
    }

    func drawerDropHighlightChanged(_ highlighted: Bool) {
        guard let layer = glassView.layer else { return }
        if highlighted {
            layer.borderWidth = 2
            layer.borderColor = NordTheme.frostCyan.withAlphaComponent(0.75).cgColor
        } else {
            layer.borderWidth = 1
            layer.borderColor = NordTheme.outerBorder.cgColor
        }
    }
}


private final class FilterChipView: NSView {
    private let onRemove: () -> Void
    init(title: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NordTheme.pillContainerFill.cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.5
        layer?.borderColor = NordTheme.hairline.cgColor
        let label = NSTextField(labelWithString: title)
        label.font = NordTheme.sansFont(size: 10.5, weight: .medium)
        label.textColor = NordTheme.primaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        let close = NSButton(title: "×", target: self, action: #selector(handleRemove))
        close.isBordered = false
        close.font = NordTheme.sansFont(size: 11, weight: .semibold)
        close.contentTintColor = NordTheme.secondaryText
        close.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        addSubview(close)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func handleRemove() { onRemove() }
}


private final class DrawerResizeHandleView: NSView {
    var onDragDelta: ((CGFloat) -> Void)?
    private var lastY: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) { lastY = NSEvent.mouseLocation.y }
    override func mouseDragged(with event: NSEvent) {
        let y = NSEvent.mouseLocation.y
        let dy = y - lastY
        lastY = y
        onDragDelta?(dy)
    }
}
