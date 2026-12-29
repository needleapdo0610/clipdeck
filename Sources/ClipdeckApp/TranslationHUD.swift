import AppKit
import ClipdeckCore

/// One non-activating panel that starts as a small "Translating…" capsule and grows into the result card.
/// Every window operation runs on the main actor and ordering out is deferred to the next run-loop turn,
/// so it never happens inside a WindowManagement transaction.
@MainActor
final class TranslationHUD: NSObject {
    struct CardContent {
        var original: String
        var translated: String
        var source: String
        var target: String
        var note: String?
        var canReplace: Bool
        var canSwap: Bool
        /// Structured lines of the translated and original text, for notes typesetting.
        var translatedLines: [TranslationLine]?
        var translatedBodies: [String]?
        var originalLines: [TranslationLine]?
        /// Lines still waiting for translation while results stream in.
        var pending: [Bool]?
        /// "8/18" while streaming.
        var progress: String?
    }

    var onCopy: ((String) -> Void)?
    var onReplace: (() -> Void)?
    var onSwap: (() -> Void)?
    var onClose: (() -> Void)?

    private var panel: NSPanel?
    private var hideGeneration = 0
    private var visible = false
    private var offscreen = false
    /// Top-left corner chosen by the user by dragging; kept across replacements until the card closes.
    private var draggedTopLeft: NSPoint?
    private var hovered = false
    private(set) var isCard = false
    private var content: CardContent?
    private var showingOriginal = false
    private var selection: CGRect?
    private var mouse = NSPoint.zero

    private let capsuleLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let header = NSTextField(labelWithString: "")
    private let grip = DragGripView()
    private let swapButton = CardButton(title: "⇄")
    private let closeButton = CardButton(title: "✕")
    private let scroll = NSScrollView()
    private let textView = TranslationTextView()
    private let noteLabel = NSTextField(labelWithString: "")
    private var buttonGlass: [CardButton: NSView] = [:]
    private let headerCopyButton = CardButton(title: "")
    private let headerReplaceButton = CardButton(title: "")
    private let headerOriginalButton = CardButton(title: "")
    private let copiedLabel = NSTextField(labelWithString: "已複製")
    private let root = CardRootView()
    private var displayOptionsObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var localClickMonitor: Any?

    static let cardWidth: CGFloat = 520

    // MARK: Progress and messages

    func show(_ message: String, spinning: Bool, near point: NSPoint, selection: CGRect? = nil, autoHide: TimeInterval? = nil) {
        if isCard && visible && spinning && autoHide == nil {
            // A new translation while the card is open: keep the card and its position, show progress in it.
            setCardBusy(true)
            return
        }
        hideGeneration += 1
        isCard = false
        root.showsProgressGlass = true
        content = nil
        self.selection = selection
        mouse = point
        let panel = ensurePanel()
        capsuleLabel.stringValue = message
        capsuleLabel.isHidden = false
        spinner.isHidden = !spinning
        if spinning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        setCardViews(hidden: true)
        capsuleLabel.sizeToFit()
        let spinnerWidth: CGFloat = spinning ? 22 : 0
        let width = min(capsuleLabel.frame.width + 28 + spinnerWidth, 560)
        let size = NSSize(width: width, height: 34)
        let screen = screenRect(for: selection, mouse: point)
        let frame = TranslationCardPlacement.frame(selection: selection, mouse: point, size: size, screen: screen)
        spinner.frame = NSRect(x: 12, y: 9, width: 16, height: 16)
        capsuleLabel.frame = NSRect(x: 14 + spinnerWidth, y: (size.height - capsuleLabel.frame.height) / 2, width: width - 22 - spinnerWidth, height: capsuleLabel.frame.height)
        // Same corner radius as the result card, so progress and result look like one surface.
        root.corner = 14
        present(panel, frame: frame)
        if let autoHide {
            let generation = hideGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide) { [weak self] in
                guard let self, self.hideGeneration == generation else { return }
                self.hide()
            }
        }
    }

    // MARK: Card

    func showCard(_ content: CardContent, selection: CGRect?, mouse: NSPoint) {
        hideGeneration += 1
        isCard = true
        root.showsProgressGlass = false
        self.content = content
        showingOriginal = false
        self.selection = selection
        self.mouse = mouse
        let panel = ensurePanel()
        capsuleLabel.isHidden = true
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        setCardViews(hidden: false)
        root.corner = 14
        layoutCard(panel)
        installMonitors()
    }

    /// Updates the card text in place, e.g. after swapping languages.
    func updateCard(_ content: CardContent) {
        guard isCard else { return }
        showCard(content, selection: selection, mouse: mouse)
    }

    /// Replaces the streaming content without resetting the original/translation toggle or position.
    func updateStreamingCard(_ content: CardContent) {
        guard isCard else { return }
        self.content = content
        if let panel { layoutCard(panel) }
    }

    func setCardBusy(_ busy: Bool) {
        guard isCard else { return }
        swapButton.isEnabled = !busy && (content?.canSwap ?? false)
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        if busy { spinner.frame = NSRect(x: swapButton.frame.minX - 22, y: swapButton.frame.minY + 2, width: 16, height: 16) }
    }

    func hide() { hide(immediately: false) }

    /// immediately orders the panel out now, so it cannot stay key while a paste is posted.
    func hide(immediately: Bool) {
        hideGeneration += 1
        guard visible, let panel else { removeMonitors(); return }
        visible = false
        isCard = false
        draggedTopLeft = nil
        removeMonitors()
        if immediately {
            panel.orderOut(nil)
        } else {
            // Order out on the next run-loop turn, never in the middle of a window transaction.
            DispatchQueue.main.async { [weak panel] in panel?.orderOut(nil) }
        }
    }

    var isVisible: Bool { visible }

    // MARK: Layout

    /// Renders tab-separated rows as a real NSTextTable grid with hairline borders and cell padding.
    static func tableText(_ text: String, color: NSColor, dark: Bool) -> NSAttributedString {
        var rows = text.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
        // Ignore trailing line breaks, but preserve a final row with empty cells.
        while rows.count > 1, rows.last == [""] { rows.removeLast() }
        let columns = rows.map(\.count).max() ?? 0
        guard columns >= 2 else {
            return NSAttributedString(string: text, attributes: [.font: NordTheme.sansFont(size: 12.5), .foregroundColor: color])
        }
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.layoutAlgorithm = .automaticLayoutAlgorithm

        let borderColor = dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12)
        let headerBg = dark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)
        let stripeBg = dark ? NSColor.white.withAlphaComponent(0.025) : NSColor.black.withAlphaComponent(0.02)
        let bodyFont = NordTheme.sansFont(size: 12.5, weight: .regular)
        let headerFont = NordTheme.sansFont(size: 12.5, weight: .semibold)

        let out = NSMutableAttributedString()
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                let cellText = c < row.count ? row[c] : ""
                let block = TranslationTableCell(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(0.75, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                if c == columns - 1 { block.rightBorder = borderColor }
                block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
                if r == 0 {
                    block.backgroundColor = headerBg
                } else if r % 2 == 0 {
                    block.backgroundColor = stripeBg
                }
                let para = NSMutableParagraphStyle()
                para.textBlocks = [block]
                para.lineSpacing = 2.5
                // Keep an empty final cell when the displayed text drops its final line break.
                let isLast = r == rows.count - 1 && c == columns - 1
                let value = isLast && cellText.isEmpty ? "\u{200B}\n" : cellText + "\n"
                out.append(NSAttributedString(string: value, attributes: [
                    .font: r == 0 ? headerFont : bodyFont,
                    .foregroundColor: color,
                    .paragraphStyle: para
                ]))
            }
        }
        return out
    }

    private func layoutCard(_ panel: NSPanel) {
        guard let content else { return }
        let screen = screenRect(for: selection, mouse: mouse)
        let limit = TranslationCardPlacement.maxSize(screen: screen, maxWidth: Self.cardWidth)
        let shown = showingOriginal ? content.original : content.translated
        let font = NordTheme.sansFont(size: 13)
        let dark = (panel.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let style = TranslationCardTypesetting.Style(
            text: dark ? NSColor(calibratedWhite: 0.93, alpha: 1) : NSColor(calibratedWhite: 0.12, alpha: 1),
            muted: dark ? NSColor(calibratedWhite: 1, alpha: 0.36) : NSColor(calibratedWhite: 0, alpha: 0.36),
            accent: dark ? NordTheme.frostCyan : NSColor(calibratedRed: 0.04, green: 0.41, blue: 0.85, alpha: 1),
            tag: dark ? NSColor(calibratedWhite: 1, alpha: 0.55) : NSColor(calibratedWhite: 0, alpha: 0.5))
        let attributed: NSAttributedString
        if showingOriginal, let lines = content.originalLines {
            attributed = TranslationCardTypesetting.attributed(lines: lines, bodies: lines.map(\.body), style: style)
        } else if !showingOriginal, let lines = content.translatedLines, let bodies = content.translatedBodies {
            attributed = TranslationCardTypesetting.attributed(lines: lines, bodies: bodies, pending: content.pending, style: style)
        } else {
            let lines = TranslationLayout.split(shown)
            attributed = TranslationCardTypesetting.attributed(lines: lines, bodies: lines.map(\.body), style: style)
        }
        let displayed = NSMutableAttributedString(attributedString:
            shown.contains("\t") ? Self.tableText(shown, color: style.text, dark: dark) : attributed)
        // A final line break creates an extra empty line, which makes the text view grow and scroll.
        // Only the displayed copy is trimmed; copying still returns the original content.
        while displayed.length > 0 {
            let range = (displayed.string as NSString).rangeOfComposedCharacterSequence(at: displayed.length - 1)
            let last = (displayed.string as NSString).substring(with: range)
            guard last.unicodeScalars.allSatisfy({ CharacterSet.newlines.contains($0) }) else { break }
            displayed.deleteCharacters(in: range)
        }
        textView.textStorage?.setAttributedString(displayed)

        let inset: CGFloat = 16
        let headerHeight: CGFloat = 40
        let footerHeight: CGFloat = inset
        let noteHeight: CGFloat = content.note == nil ? 0 : 20
        // Width follows the longest line, within limits.
        let longest = shown.components(separatedBy: "\n").map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = min(limit.width, max(360, ceil(longest) + inset * 2 + 40))
        // A legacy scroller takes width from the clip view, so wrap text before it.
        let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let fullTextWidth = width - inset * 2
        func measure(_ textWidth: CGFloat) -> CGFloat {
            textView.frame = NSRect(x: 0, y: 0, width: textWidth, height: 100000)
            textView.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
            guard let container = textView.textContainer, let manager = textView.layoutManager,
                  let storage = textView.textStorage else { return 20 }
            manager.ensureLayout(for: container)

            // Trailing newlines (including the end of a table) produce an empty extra line.
            // Size the card to the visible content, including table borders and cell padding.
            let text = storage.string as NSString
            var end = text.length
            while end > 0, CharacterSet.newlines.contains(Unicode.Scalar(text.character(at: end - 1)) ?? " ") {
                end -= 1
            }
            guard end > 0 else { return 16 }

            var bottom: CGFloat = 0
            storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let style = value as? NSParagraphStyle else { return }
                for block in style.textBlocks {
                    let glyph = manager.glyphIndexForCharacter(at: range.location)
                    if glyph < manager.numberOfGlyphs {
                        bottom = max(bottom, manager.boundsRect(for: block, at: glyph, effectiveRange: nil).maxY)
                    }
                }
            }
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: 0, length: end), actualCharacterRange: nil)
            manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                bottom = max(bottom, rect.maxY)
            }
            let scale = panel.backingScaleFactor > 0 ? panel.backingScaleFactor : 2
            return ceil((bottom + textView.textContainerOrigin.y) * scale) / scale
        }
        var textWidth = fullTextWidth
        var textHeight = measure(textWidth)
        let maxText = max(40, limit.height - headerHeight - footerHeight - noteHeight)
        if textHeight > maxText {
            textWidth = fullTextWidth - scrollerWidth
            textHeight = measure(textWidth)
        }
        let bodyHeight = min(textHeight, maxText)
        let height = headerHeight + bodyHeight + noteHeight + footerHeight

        var title = Self.direction(content.source, content.target) + (showingOriginal ? "  ·  Original" : "")
        if let progress = content.progress { title += "  ·  " + progress }
        header.stringValue = title
        header.sizeToFit()
        grip.frame = NSRect(x: inset, y: height - headerHeight + 12, width: 10, height: 16)
        header.frame = NSRect(x: inset + 18, y: height - headerHeight + (headerHeight - header.frame.height) / 2, width: width - 140, height: header.frame.height)
        closeButton.frame = NSRect(x: width - inset - 28, y: height - headerHeight + 6, width: 28, height: 28)
        swapButton.frame = NSRect(x: width - inset - 60, y: height - headerHeight + 6, width: 28, height: 28)
        swapButton.isHidden = !content.canSwap
        swapButton.toolTip = "Translate the other way"

        scroll.frame = NSRect(x: inset, y: footerHeight + noteHeight, width: width - inset * 2, height: bodyHeight)
        textView.frame = NSRect(x: 0, y: 0, width: textWidth, height: max(bodyHeight, textHeight))
        scroll.hasVerticalScroller = textHeight > bodyHeight + 1
        if textHeight <= bodyHeight + 1 { resetScrollToTop() }

        noteLabel.stringValue = content.note ?? ""
        noteLabel.isHidden = content.note == nil
        noteLabel.frame = NSRect(x: inset, y: footerHeight - 2, width: width - inset * 2, height: 16)

        // Actions live in the header as compact icon buttons.
        layoutHeaderActions(width: width, height: height, headerHeight: headerHeight, inset: inset, canReplace: content.canReplace)

        var frame = TranslationCardPlacement.frame(selection: selection, mouse: mouse, size: NSSize(width: width, height: height), screen: screen)
        if let topLeft = draggedTopLeft {
            frame = TranslationCardPlacement.clamp(CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height), screens: NSScreen.screens.map(\.visibleFrame))
        }
        syncButtonGlass()
        present(panel, frame: frame)
        if textHeight <= bodyHeight + 1 { resetScrollToTop() }
        setCardBusy(false)
    }

    private func resetScrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func layoutHeaderActions(width: CGFloat, height: CGFloat, headerHeight: CGFloat, inset: CGFloat, canReplace: Bool) {
        let y = height - headerHeight + 6
        var right = swapButton.isHidden ? closeButton.frame.minX : swapButton.frame.minX
        for b in [headerOriginalButton, headerReplaceButton, headerCopyButton] {
            if b === headerReplaceButton && !canReplace { b.isHidden = true; continue }
            b.isHidden = false
            right -= 32
            b.frame = NSRect(x: right, y: y, width: 28, height: 28)
        }
        headerOriginalButton.image = NSImage(systemSymbolName: showingOriginal ? "character.bubble" : "eye", accessibilityDescription: showingOriginal ? "Show translation" : "Show original")
        headerOriginalButton.toolTip = showingOriginal ? "Show translation (O)" : "Show original (O)"
        copiedLabel.sizeToFit()
        copiedLabel.frame.origin = NSPoint(x: headerCopyButton.frame.minX - copiedLabel.frame.width - 6, y: round(header.frame.midY - copiedLabel.frame.height / 2))
        let titleMaxWidth = max(60, (copiedLabel.isHidden ? headerCopyButton.frame.minX : copiedLabel.frame.minX) - (inset + 24))
        header.frame.size.width = min(header.frame.width, titleMaxWidth)
    }

    /// Keeps each button's glass capsule aligned with the button, and hides it when the button is hidden.
    func syncButtonGlass() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        for (button, glass) in buttonGlass {
            glass.frame = button.frame
            glass.isHidden = button.isHidden || reduce || !isCard
            if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView { g.cornerRadius = button.frame.height / 2 }
            button.usesGlass = !reduce
            button.needsDisplay = true
        }
    }

    static func direction(_ source: String, _ target: String) -> String {
        func short(_ code: String) -> String {
            switch code {
            case "en": return "EN"
            case "zh-Hant": return "繁中"
            case "zh-Hans": return "简中"
            default: return code.uppercased()
            }
        }
        return "\(short(source)) → \(short(target))"
    }

    private func screenRect(for selection: CGRect?, mouse: NSPoint) -> CGRect {
        let screens = NSScreen.screens
        let frames = screens.map(\.visibleFrame)
        let chosen = TranslationCardPlacement.screen(for: selection, mouse: mouse, screens: frames)
        return chosen == .zero ? (NSScreen.main?.visibleFrame ?? .zero) : chosen
    }

    private func present(_ panel: NSPanel, frame: NSRect) {
        let animate = visible && panel.frame.size != frame.size
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
        root.frame = NSRect(origin: .zero, size: frame.size)
        root.needsDisplay = true
        root.applyColors()
        if !visible && !offscreen {
            visible = true
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func setCardViews(hidden: Bool) {
        defer { syncButtonGlass() }
        for v in [grip, header, swapButton, closeButton, scroll, noteLabel, headerCopyButton, headerReplaceButton, headerOriginalButton] as [NSView] { v.isHidden = hidden }
        if hidden { copiedLabel.isHidden = true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = CardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        root.wantsLayer = true
        root.layer?.cornerCurve = .continuous
        root.layer?.borderWidth = 1
        root.layer?.masksToBounds = true
        displayOptionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.root.applyColors()
                self?.syncButtonGlass()
            }
        }

        capsuleLabel.font = NordTheme.sansFont(size: 12.5, weight: .medium)
        capsuleLabel.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        header.font = NordTheme.sansFont(size: 11.5, weight: .semibold)
        header.toolTip = "Drag to move"
        swapButton.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Swap languages")
        swapButton.imagePosition = .imageOnly
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.imagePosition = .imageOnly
        root.onHover = { [weak self] inside in self?.hovered = inside }
        header.textColor = .secondaryLabelColor

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .legacy
        scroll.verticalScroller = CapsuleScroller()

        noteLabel.font = NordTheme.sansFont(size: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.lineBreakMode = .byTruncatingTail

        for (b, symbol, tip, action) in [
            (headerCopyButton, "doc.on.doc", "Copy (⌘C)", #selector(copyTapped)),
            (headerReplaceButton, "arrow.uturn.down", "Replace selection (⌘↩)", #selector(replaceTapped)),
            (headerOriginalButton, "eye", "Show original (O)", #selector(originalTapped))
        ] {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.imagePosition = .imageOnly
            b.toolTip = tip
            b.target = self
            b.action = action
        }
        copiedLabel.font = NordTheme.sansFont(size: 11, weight: .medium)
        copiedLabel.textColor = .systemGreen
        copiedLabel.isHidden = true
        swapButton.target = self; swapButton.action = #selector(swapTapped)
        closeButton.target = self; closeButton.action = #selector(closeTapped)

        for v in [capsuleLabel, spinner, grip, header, copiedLabel, headerCopyButton, headerReplaceButton, headerOriginalButton, swapButton, closeButton, scroll, noteLabel] as [NSView] { root.addSubview(v) }
        if #available(macOS 26.0, *) {
            for b in [headerCopyButton, headerReplaceButton, headerOriginalButton, swapButton, closeButton] {
                let g = NSGlassEffectView()
                g.style = .regular
                if #available(macOS 27.0, *) { g.effectIsInteractive = true }
                root.addSubview(g, positioned: .below, relativeTo: b)
                buttonGlass[b] = g
                b.usesGlass = true
            }
        }
        panel.contentView = root
        self.panel = panel
        return panel
    }

    // MARK: Actions

    @objc private func copyTapped() {
        guard let content else { return }
        onCopy?(showingOriginal ? content.original : content.translated)
        headerCopyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        headerCopyButton.contentTintColor = .systemGreen
        copiedLabel.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.headerCopyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
            self.headerCopyButton.contentTintColor = nil
            self.copiedLabel.isHidden = true
        }
    }

    @objc private func replaceTapped() { onReplace?() }
    @objc private func originalTapped() {
        showingOriginal.toggle()
        if let panel { layoutCard(panel) }
    }
    @objc private func swapTapped() { onSwap?() }
    @objc private func closeTapped() { hide(); onClose?() }

    /// Copies the shown text when the card is key and the user presses ⌘C with no text selected inside it.
    func copyFromKeyboard() -> Bool {
        guard isCard, visible, let content else { return false }
        if textView.selectedRange().length > 0 { return false }
        onCopy?(showingOriginal ? content.original : content.translated)
        return true
    }

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCard else { return event }
            if event.keyCode == 53 {
                let key = self.panel?.isKeyWindow == true
                if TranslationCardDismissal.closes(on: .escape, cardIsKey: key, pointerOverCard: self.pointerOverCard) {
                    self.hide(); self.onClose?(); return nil
                }
                return event
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c", self.panel?.isKeyWindow == true, self.copyFromKeyboard() { return nil }
            if event.modifierFlags.contains(.command), event.keyCode == 36, self.headerReplaceButton.isHidden == false, self.content?.canReplace == true {
                self.replaceTapped(); return nil
            }
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty, event.charactersIgnoringModifiers?.lowercased() == "o",
               self.panel?.isKeyWindow == true, self.textView.window?.firstResponder !== self.textView || self.textView.selectedRange().length == 0 {
                self.originalTapped(); return nil
            }
            return event
        }
        // Esc while another app is active reaches this global monitor; it closes the card only while the pointer is over it.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCard, event.keyCode == 53 else { return }
            let key = self.panel?.isKeyWindow == true
            if TranslationCardDismissal.closes(on: .escape, cardIsKey: key, pointerOverCard: self.pointerOverCard) {
                self.hide(); self.onClose?()
            }
        }
    }

    private var pointerOverCard: Bool {
        guard let panel, visible else { return false }
        return hovered || panel.frame.contains(NSEvent.mouseLocation)
    }

    /// Called by the translator when a result message should not replace an open card silently.
    var cardIsOpen: Bool { isCard && visible }

    private func removeMonitors() {
        for m in [keyMonitor, clickMonitor, localClickMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(m) }
        keyMonitor = nil; clickMonitor = nil; localClickMonitor = nil
    }

    deinit {
        if let displayOptionsObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(displayOptionsObserver)
        }
    }

    // MARK: Offscreen rendering for review

    /// Renders the progress HUD into a bitmap without showing it on screen.
    func renderProgressForReview(_ message: String, dark: Bool) -> NSBitmapImageRep? {
        offscreen = true
        show(message, spinning: true, near: NSPoint(x: 400, y: 400))
        guard let panel, let view = panel.contentView else { return nil }
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.appearance = panel.appearance
        root.applyColors()
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        hide()
        return rep
    }

    /// Renders the card into a bitmap without showing it on screen.
    func renderCardForReview(_ content: CardContent, dark: Bool) -> NSBitmapImageRep? {
        offscreen = true
        showCard(content, selection: nil, mouse: NSPoint(x: 400, y: 400))
        guard let panel, let view = panel.contentView else { return nil }
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.appearance = panel.appearance
        layoutCard(panel)
        root.applyColors()
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        hide()
        return rep
    }
}

extension TranslationHUD: NSWindowDelegate {
    public func windowDidMove(_ notification: Notification) {
        guard isCard, visible, let panel, !offscreen else { return }
        let clamped = TranslationCardPlacement.clamp(panel.frame, screens: NSScreen.screens.map(\.visibleFrame))
        if clamped.origin != panel.frame.origin { panel.setFrameOrigin(clamped.origin) }
        draggedTopLeft = NSPoint(x: clamped.minX, y: clamped.maxY)
    }

    public func windowWillClose(_ notification: Notification) {}
}

extension TranslationHUD {
    /// Forgets the dragged position, e.g. when the card is closed.
    func resetDraggedPosition() { draggedTopLeft = nil }
}

/// Borderless panel that may become key (for selecting text) without activating Clipdeck.
final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class CardRootView: NSView {
    var corner: CGFloat = 17 { didSet { layer?.cornerRadius = corner } }
    var onHover: ((Bool) -> Void)?
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        hoverTracking = t
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override var mouseDownCanMoveWindow: Bool { true }

    /// Card buttons are drawn compact, but their hit area extends to at least 44pt.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for case let button as CardButton in subviews where !button.isHidden && button.isEnabled {
            var r = button.frame
            r = r.insetBy(dx: -max(0, (44 - r.width) / 2), dy: -max(0, (44 - r.height) / 2))
            if r.contains(local) { return button }
        }
        return super.hitTest(point)
    }
    private let effect = NSVisualEffectView()
    private var progressGlass: NSView?
    var showsProgressGlass = false { didSet { applyColors() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.autoresizingMask = [.width, .height]
        addSubview(effect, positioned: .below, relativeTo: nil)
        wantsLayer = true
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.style = .regular
            g.cornerRadius = 14
            g.autoresizingMask = [.width, .height]
            addSubview(g, positioned: .below, relativeTo: nil)
            progressGlass = g
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        effect.frame = bounds
        progressGlass?.frame = bounds
        if #available(macOS 26.0, *), let g = progressGlass as? NSGlassEffectView { g.cornerRadius = corner }
        layer?.cornerRadius = corner
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Same smoked surface as the Clipdeck drawer (DesignSystem smokedTint + scrim).
        effect.isHidden = true
        // The progress HUD is floating chrome, so it uses Liquid Glass; the result card is fully opaque in both modes.
        let glassHUD = showsProgressGlass && progressGlass != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        progressGlass?.isHidden = !glassHUD
        if glassHUD {
            layer?.backgroundColor = NSColor.clear.cgColor
        } else {
            layer?.backgroundColor = dark ? NSColor(calibratedRed: 0.062, green: 0.078, blue: 0.106, alpha: 1).cgColor : NSColor(calibratedRed: 0.965, green: 0.97, blue: 0.98, alpha: 1).cgColor
        }
        layer?.borderColor = dark ? NSColor.white.withAlphaComponent(0.12).cgColor : NSColor.black.withAlphaComponent(0.10).cgColor
        // A hairline highlight along the top edge.
        layer?.cornerCurve = .continuous
    }
}

/// Small rounded button used in the translation card.
final class CardButton: NSButton {
    var prominent = false { didSet { needsDisplay = true } }
    var usesGlass = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        setButtonType(.momentaryChange)
        font = NordTheme.sansFont(size: 12, weight: .medium)
    }
    convenience init(title: String) {
        self.init(frame: .zero)
        self.title = title
    }
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        if !usesGlass {
            let base: CGFloat = prominent ? 0.16 : 0.07
            let alpha = base + (hovering ? 0.06 : 0) + (isHighlighted ? 0.06 : 0)
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(isEnabled ? alpha : alpha * 0.5).setFill()
            path.fill()
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.10).setStroke()
            path.lineWidth = 1
            path.stroke()
        } else if prominent || isHighlighted {
            // Tint the primary action slightly so it reads as the default.
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(isHighlighted ? 0.14 : 0.08).setFill()
            path.fill()
        }
        let color = (dark ? NSColor.white : NSColor.black).withAlphaComponent(isEnabled ? 0.88 : 0.4)
        if imagePosition == .imageOnly, let image {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [color]))
            let symbol = image.withSymbolConfiguration(config) ?? image
            let size = symbol.size
            symbol.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            return
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

/// Thin trackless capsule knob.
final class CapsuleScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func drawKnob() {
        let r = rect(for: .knob).insetBy(dx: 3, dy: 2)
        guard r.width > 0, r.height > 0 else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.width / 2, yRadius: r.width / 2).fill()
    }
}

/// Six-dot drag handle shown in the card header.
final class DragGripView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.32).setFill()
        for col in 0..<2 {
            for row in 0..<3 {
                let x = CGFloat(col) * 6 + 1, y = CGFloat(row) * 6 + 1
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 3, height: 3)).fill()
            }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


private final class TranslationTableCell: NSTextTableBlock {
    var rightBorder: NSColor?

    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange, layoutManager layout: NSLayoutManager) {
        guard let color = rightBorder else {
            super.drawBackground(withFrame: frameRect, in: controlView, characterRange: charRange, layoutManager: layout)
            return
        }
        let glyph = layout.glyphIndexForCharacter(at: charRange.location)
        var bounds = layout.boundsRect(for: self, at: glyph, effectiveRange: nil)
        guard !bounds.isEmpty else {
            super.drawBackground(withFrame: frameRect, in: controlView, characterRange: charRange, layoutManager: layout)
            return
        }
        bounds.size.width = min(bounds.width, (layout.textContainers.first?.containerSize.width ?? bounds.maxX) - bounds.minX)
        // Draw the outer right border inside the text container so it is never clipped.
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: bounds.minX - 4, y: bounds.minY - 4, width: bounds.width + 3, height: bounds.height + 8).clip()
        super.drawBackground(withFrame: frameRect, in: controlView, characterRange: charRange, layoutManager: layout)
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSRect(x: bounds.maxX - 3, y: bounds.minY - 4, width: 4, height: bounds.height + 8).clip()
        color.setFill()
        NSRect(x: bounds.maxX - 1, y: max(0, bounds.minY), width: 1, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Keeps table borders at the edges of the text container instead of shifting the content out of view.
private final class TranslationTextView: NSTextView {
    override var textContainerOrigin: NSPoint { .zero }
}
