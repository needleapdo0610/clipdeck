import AppKit
import Carbon
import ClipdeckCore
import CoreGraphics

/// Floating Liquid Glass panel for the sequential paste queue (#28, #29).
public final class PasteQueuePanelController: NSObject {
    public let queue: PasteQueue
    private let panel: NSPanel
    private let glassView: NSVisualEffectView
    private let countBadge = NSTextField(labelWithString: "0")
    private let statusLabel = NSTextField(labelWithString: "Copying adds to queue · ⌘V pastes next")
    private let plainTextButton = NSButton(title: "Plain", target: nil, action: nil)
    private let reverseButton = NSButton(title: "Reverse", target: nil, action: nil)
    private let undoButton = NSButton(title: "Undo", target: nil, action: nil)
    private let pasteAllButton = NSButton(title: "Paste All", target: nil, action: nil)
    private let listStack = NSStackView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "Copy items or drop clips here")

    public var onPasteClip: ((ClipItem, Bool) -> Void)?
    public var onPasteAll: (([ClipItem], Bool) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isSynthesizingPaste = false

    public var isVisible: Bool { panel.isVisible }

    public init(queue: PasteQueue = PasteQueue()) {
        self.queue = queue

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 340),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        glassView = NSVisualEffectView()
        glassView.material = .hudWindow
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.wantsLayer = true
        glassView.layer?.cornerRadius = 16
        glassView.layer?.masksToBounds = true
        glassView.layer?.borderWidth = 1
        glassView.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        super.init()
        buildUI()
    }

    private func buildUI() {
        let root = QueueDropContainerView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.onDropStrings = { [weak self] texts in
            guard let self else { return }
            let clips = texts.map { text in
                ClipItem(
                    kind: ContentClassifier.classify(text: text).kind,
                    contentHash: ClipDraft.contentHash(forText: text),
                    textContent: text,
                    title: text,
                    byteSize: text.utf8.count
                )
            }
            self.queue.enqueueFromDrawer(clips)
            self.refreshUI()
            self.syncEventTap()
        }
        glassView.addSubview(root)
        panel.contentView = glassView

        let titleLabel = NSTextField(labelWithString: "Paste Queue")
        titleLabel.font = NordTheme.sansFont(size: 13, weight: .semibold)
        titleLabel.textColor = NordTheme.primaryText
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        countBadge.font = NordTheme.monoFont(size: 10.5, weight: .semibold)
        countBadge.textColor = NordTheme.primaryText
        countBadge.alignment = .center
        countBadge.wantsLayer = true
        countBadge.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        countBadge.layer?.cornerRadius = 6
        countBadge.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "×", target: self, action: #selector(handleClose))
        closeBtn.isBordered = false
        closeBtn.font = NordTheme.sansFont(size: 15, weight: .medium)
        closeBtn.contentTintColor = NordTheme.secondaryText
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleLabel)
        header.addSubview(countBadge)
        header.addSubview(closeBtn)

        statusLabel.font = NordTheme.sansFont(size: 10.5, weight: .regular)
        statusLabel.textColor = NordTheme.secondaryText
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.alignment = .centerY
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        for (btn, sel) in [
            (plainTextButton, #selector(handleTogglePlain)),
            (reverseButton, #selector(handleReverse)),
            (undoButton, #selector(handleUndo)),
            (pasteAllButton, #selector(handlePasteAll))
        ] {
            btn.target = self
            btn.action = sel
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.font = NordTheme.sansFont(size: 11, weight: .medium)
            toolbar.addArrangedSubview(btn)
        }

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        listStack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let docView = NSView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(listStack)
        scrollView.documentView = docView

        emptyLabel.font = NordTheme.sansFont(size: 11.5, weight: .regular)
        emptyLabel.textColor = NordTheme.secondaryText
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(statusLabel)
        root.addSubview(toolbar)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: glassView.topAnchor),
            root.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),

            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            countBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            countBadge.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            countBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            toolbar.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),

            listStack.topAnchor.constraint(equalTo: docView.topAnchor),
            listStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            listStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])
    }

    public func startAndShow() {
        queue.start()
        showPanel()
    }

    public func enqueueFromDrawerAndShow(_ clips: [ClipItem]) {
        queue.enqueueFromDrawer(clips)
        showPanel()
    }

    public func enqueueCaptured(_ clip: ClipItem, privacyAllowed: Bool) {
        guard queue.isActive else { return }
        _ = queue.enqueueCaptured(clip, privacyAllowed: privacyAllowed)
        refreshUI()
        syncEventTap()
    }

    public func stopAndHide() {
        disableEventTap()
        queue.stop()
        panel.orderOut(nil)
    }

    public func setSharingHidden(_ hidden: Bool) {
        panel.sharingType = hidden ? .none : .readOnly
    }

    private func showPanel() {
        if !panel.isVisible {
            let screen = NSScreen.main ?? NSScreen.screens.first
            if let visible = screen?.visibleFrame {
                let x = visible.maxX - panel.frame.width - 20
                let y = visible.maxY - panel.frame.height - 60
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
        refreshUI()
        panel.orderFrontRegardless()
        syncEventTap()
    }

    public func refreshUI() {
        countBadge.stringValue = "\(queue.items.count)"
        plainTextButton.title = queue.plainTextMode ? "Plain ✓" : "Plain"
        reverseButton.isEnabled = queue.items.count > 1
        undoButton.isEnabled = queue.canUndo
        pasteAllButton.isEnabled = !queue.items.isEmpty
        emptyLabel.isHidden = !queue.items.isEmpty

        switch queue.interceptionState {
        case .permissionDenied:
            statusLabel.stringValue = "Grant Accessibility to intercept ⌘V (click to paste)"
        case .tapDisabled:
            statusLabel.stringValue = "⌘V interception paused · double-click row to paste"
        case .active:
            statusLabel.stringValue = "⌘V pastes next item · double-click to paste any"
        case .inactive:
            statusLabel.stringValue = "Copying adds to queue · ⌘V pastes next"
        }

        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (idx, entry) in queue.items.enumerated() {
            let row = QueueRowView(index: idx, entry: entry)
            row.onDoubleClick = { [weak self] in
                guard let self, let popped = self.queue.dequeue(entryID: entry.id) else { return }
                self.refreshUI()
                self.syncEventTap()
                self.onPasteClip?(popped.clip, self.queue.plainTextMode)
            }
            row.onRemove = { [weak self] in
                guard let self else { return }
                self.queue.remove(entryID: entry.id)
                self.refreshUI()
                self.syncEventTap()
            }
            row.onMoveUp = idx > 0 ? { [weak self] in
                self?.queue.move(fromIndex: idx, toIndex: idx - 1)
                self?.refreshUI()
            } : nil
            row.onMoveDown = idx + 1 < queue.items.count ? { [weak self] in
                self?.queue.move(fromIndex: idx, toIndex: idx + 1)
                self?.refreshUI()
            } : nil
            row.translatesAutoresizingMaskIntoConstraints = false
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -16).isActive = true
        }
    }

    // MARK: - Actions

    @objc private func handleClose() { stopAndHide() }

    @objc private func handleTogglePlain() {
        queue.plainTextMode.toggle()
        refreshUI()
    }

    @objc private func handleReverse() {
        queue.reverse()
        refreshUI()
    }

    @objc private func handleUndo() {
        queue.undo()
        refreshUI()
        syncEventTap()
    }

    @objc private func handlePasteAll() {
        let clips = queue.items.map(\.clip)
        guard !clips.isEmpty else { return }
        queue.markAllPasted()
        refreshUI()
        syncEventTap()
        onPasteAll?(clips, queue.plainTextMode)
    }

    // MARK: - Non-blocking ⌘V Event Tap

    private func syncEventTap() {
        guard queue.shouldInterceptPaste else {
            disableEventTap()
            queue.setInterceptionState(.inactive)
            return
        }
        guard AXIsProcessTrusted() else {
            disableEventTap()
            queue.setInterceptionState(.permissionDenied)
            refreshUI()
            return
        }
        if eventTap != nil {
            queue.setInterceptionState(.active)
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<PasteQueuePanelController>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = controller.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown, !controller.isSynthesizingPaste, controller.queue.shouldInterceptPaste else {
                    return Unmanaged.passUnretained(event)
                }
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
                // Intercept bare ⌘V (keyCode 9) only
                if keyCode == 9 && flags == .maskCommand {
                    DispatchQueue.main.async {
                        controller.pasteNextFromTap()
                    }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            queue.setInterceptionState(.tapDisabled)
            refreshUI()
            return
        }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        queue.setInterceptionState(.active)
    }

    private func pasteNextFromTap() {
        guard let next = queue.dequeueNext() else {
            syncEventTap()
            return
        }
        refreshUI()
        isSynthesizingPaste = true
        onPasteClip?(next.clip, queue.plainTextMode)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self else { return }
            self.isSynthesizingPaste = false
            self.syncEventTap()
        }
    }

    private func disableEventTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
    }

    deinit {
        disableEventTap()
    }
}

private final class QueueDropContainerView: NSView {
    var onDropStrings: (([String]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let str = sender.draggingPasteboard.string(forType: .string), !str.isEmpty {
            onDropStrings?([str])
            return true
        }
        return false
    }
}

private final class QueueRowView: NSView {
    var onDoubleClick: (() -> Void)?
    var onRemove: (() -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?

    init(index: Int, entry: PasteQueueEntry) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0).cgColor
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor

        let num = NSTextField(labelWithString: "\(index + 1)")
        num.font = NordTheme.monoFont(size: 10, weight: .semibold)
        num.textColor = NordTheme.secondaryText
        num.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: entry.previewTitle)
        title.font = NordTheme.sansFont(size: 11.5, weight: .medium)
        title.textColor = NordTheme.primaryText
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let removeBtn = NSButton(title: "×", target: self, action: #selector(handleRemove))
        removeBtn.isBordered = false
        removeBtn.font = NordTheme.sansFont(size: 13, weight: .medium)
        removeBtn.contentTintColor = NordTheme.secondaryText
        removeBtn.translatesAutoresizingMaskIntoConstraints = false

        addSubview(num)
        addSubview(title)
        addSubview(removeBtn)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            num.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            num.centerYAnchor.constraint(equalTo: centerYAnchor),
            num.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: num.trailingAnchor, constant: 4),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: removeBtn.leadingAnchor, constant: -6),
            removeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            removeBtn.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleRemove() { onRemove?() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Paste Now", action: #selector(ctxPaste), keyEquivalent: "").target = self
        if onMoveUp != nil {
            m.addItem(withTitle: "Move Up", action: #selector(ctxUp), keyEquivalent: "").target = self
        }
        if onMoveDown != nil {
            m.addItem(withTitle: "Move Down", action: #selector(ctxDown), keyEquivalent: "").target = self
        }
        m.addItem(withTitle: "Remove", action: #selector(handleRemove), keyEquivalent: "").target = self
        return m
    }

    @objc private func ctxPaste() { onDoubleClick?() }
    @objc private func ctxUp() { onMoveUp?() }
    @objc private func ctxDown() { onMoveDown?() }
}
