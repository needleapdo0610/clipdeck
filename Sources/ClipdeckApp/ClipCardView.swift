import AppKit
import ClipdeckCore
import QuartzCore

public final class ClipCardView: FirstClickView {
    public static let cardSize = NSSize(width: 236, height: 196)

    public let item: ClipItem
    public private(set) var index: Int
    private var shortcutPill: NSView?
    private var shortcutLabel: NSTextField?
    private let maskSecrets: Bool

    private var isHovered = false
    private var isOnscreen = false
    private weak var previewImageView: NSImageView?
    private var imageWidth: NSLayoutConstraint?
    private var imageHeight: NSLayoutConstraint?
    private weak var textLabel: NSTextField?
    private weak var textContainer: NSView?
    private weak var wrappedLabel: NSTextField?
    private var linkFavicon: NSView?
    private var wrappedText = NSAttributedString()
    private var wrappedLayoutSize = NSSize.zero
    private weak var pasteButton: CardActionButton?
    private weak var moreButton: NSView?

    /// GIFs animate only while their card is on screen.
    public func setOnscreen(_ onscreen: Bool) {
        isOnscreen = onscreen
        guard item.isGIF, let previewImageView else { return }
        previewImageView.animates = onscreen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    private var tracking: NSTrackingArea?
    private let quickActionsStack = NSStackView()
    private var copyFeedbackGeneration = 0
    private var isShowingCopied = false

    public var isSelected: Bool = false {
        didSet {
            updateBorderAndFill()
            updateActionsVisibility()
        }
    }

    private func updateActionsVisibility() {
        let visible = isHovered || isSelected || isShowingCopied
        quickActionsStack.alphaValue = visible ? 1 : 0
    }

    public var onSelect: (() -> Void)?
    public var onEditImage: (() -> Void)?
    public var onOCRImage: (() -> Void)?
    public var onCopy: (() -> Void)?
    public var onOpen: (() -> Void)?
    public var onOpenWith: ((URL) -> Void)?
    public var onPaste: ((Bool) -> Void)?
    public var onPreview: (() -> Void)?
    public var onTransform: (() -> Void)?
    public var onDelete: (() -> Void)?
    public var onTogglePinboard: ((String) -> Void)?
    public var pinboardsProvider: (() -> [Pinboard])?
    /// ⌘-click and ⇧-click.
    public var onToggleSelect: (() -> Void)?
    public var onExtendSelect: (() -> Void)?
    /// The clips a menu action applies to: the whole multi-selection when this card is in it, else this clip.
    public var actionTargetsProvider: (() -> [ClipItem])?
    /// The pinboard tab being shown, or nil for history; read when the context menu opens.
    public var activePinboardProvider: (() -> String?)?
    public var onMoveInPinboard: ((Int) -> Void)?
    public var onMoveToPinboard: ((String) -> Void)?
    public var onEditLabels: (() -> Void)?
    public var onClearLabels: (() -> Void)?
    /// Opens the content editor; offered for text, code, link and color clips.
    public var onEditContent: (() -> Void)?
    /// False while the user pastes plain text by default, so drags carry only the plain string.
    public var includesRichTextOnDrag: () -> Bool = { true }
    /// Saves a title edited inline on the card (keywords unchanged).
    public var onSaveTitle: ((String?) -> Void)?
    /// Shows the clip in the list it came from; set while a search or filter is narrowing the drawer.
    public var onJumpToOriginal: (() -> Void)?
    public var onAddToPasteQueue: (() -> Void)?
    /// Where a global search result is saved (pinboard names or "History"); nil hides the pill.
    public var locationBadge: String? {
        didSet {
            guard locationBadge != oldValue else { return }
            locationLabel.stringValue = locationBadge ?? ""
            locationPill.toolTip = locationBadge
            locationPill.isHidden = locationBadge == nil
            if locationPill.isHidden {
                NSLayoutConstraint.deactivate(locationConstraints)
            } else {
                NSLayoutConstraint.activate(locationConstraints)
            }
        }
    }
    private let locationPill = NSView()
    private var locationConstraints: [NSLayoutConstraint] = []
    private let locationLabel = NSTextField(labelWithString: "")
    private var titleField: NSTextField?

    /// Set by the drawer for cards in a pinboard tab: unlabeled cards offer "Add title" on hover.
    public var showsAddTitleAffordance: Bool = false {
        didSet { updateLabelRow() }
    }

    private static let chipRowHeight: CGFloat = 18
    private var badgePill: NSView?
    private var footerView: NSView?
    private var statsLabelView: NSTextField?
    private var pinIconView: NSView?
    private var chipRow: NSView?
    private let addTitleHint = NSView()
    private var bodyTopBelowDivider: NSLayoutConstraint?
    private var bodyTopBelowChipRow: NSLayoutConstraint?
    private var swatchHeight: NSLayoutConstraint?

    weak var dragDelegate: ClipDragDelegate?
    var isDragPlaceholder = false
    var placeholderOverlay: NSView?
    public var isMultiSelected: Bool = false {
        didSet { updateBorderAndFill() }
    }
    private let multiSelectBadge = NSImageView()
    private let specularLine = CALayer()
    private var isPressed = false
    private var dragStartPoint: NSPoint?
    private var didStartDrag = false
    private var pendingClickPaste: Bool?

    public init(item: ClipItem, index: Int, isSelected: Bool, maskSecrets: Bool) {
        self.item = item
        self.index = index
        self.isSelected = isSelected
        self.maskSecrets = maskSecrets
        super.init(frame: NSRect(origin: .zero, size: Self.cardSize))

        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.cardSize.width),
            { let c = heightAnchor.constraint(equalToConstant: Self.cardSize.height); c.priority = .defaultLow; return c }()
        ])

        layer?.masksToBounds = false
        layer?.addSublayer(specularLine)

        multiSelectBadge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Selected")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        multiSelectBadge.contentTintColor = NordTheme.appleBlue
        multiSelectBadge.isHidden = true
        multiSelectBadge.translatesAutoresizingMaskIntoConstraints = false

        buildLayout()
        addSubview(multiSelectBadge)
        NSLayoutConstraint.activate([
            multiSelectBadge.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            multiSelectBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            multiSelectBadge.widthAnchor.constraint(equalToConstant: 18),
            multiSelectBadge.heightAnchor.constraint(equalToConstant: 18)
        ])
        updateBorderAndFill()
    }

    /// Updates the command-number badge after neighbouring cards are removed, without rebuilding the card.
    public func updateIndex(_ newIndex: Int) {
        guard newIndex != index else { return }
        index = newIndex
        shortcutLabel?.stringValue = "⌘\(newIndex + 1)"
        shortcutPill?.isHidden = newIndex >= 9
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        specularLine.frame = CGRect(x: 12, y: bounds.height - 1.0, width: max(0, bounds.width - 24), height: 0.75)
        CATransaction.commit()
        updateTextFade()

        if let imageView = previewImageView, let container = imageView.superview, let image = imageView.image {
            container.layoutSubtreeIfNeeded()
            let area = container.bounds
            let size = image.size
            if area.width > 0, area.height > 0, size.width > 0, size.height > 0 {
                // Preserve the whole picture, limiting enlargement so tiny pictures stay clear.
                let fit = min(area.width / size.width, area.height / size.height)
                let scale = min(fit, 2)
                let drawn = NSSize(width: floor(size.width * scale), height: floor(size.height * scale))
                if imageWidth?.constant != drawn.width { imageWidth?.constant = drawn.width }
                if imageHeight?.constant != drawn.height { imageHeight?.constant = drawn.height }
            }
        }

        if let label = wrappedLabel, let container = label.superview, label.bounds.width > 0 {
            container.layoutSubtreeIfNeeded()
            let top: CGFloat = item.kind == .link ? 2 : 28
            let available = NSSize(width: label.bounds.width, height: container.bounds.height - top)
            if available.width > 0, available.height > 0, available != wrappedLayoutSize, let cell = label.cell {
                wrappedLayoutSize = available
                let attributes = wrappedText.length > 0 ? wrappedText.attributes(at: 0, effectiveRange: nil) : [:]
                let measureBounds = NSRect(x: 0, y: 0, width: available.width, height: 10000)

                func fits(_ text: NSAttributedString) -> Bool {
                    label.attributedStringValue = text
                    return ceil(cell.cellSize(forBounds: measureBounds).height) <= available.height
                }

                if !fits(wrappedText) {
                    let characters = Array(wrappedText.string)
                    var low = 0
                    var high = characters.count
                    while low < high {
                        let middle = (low + high + 1) / 2
                        let length = String(characters[..<middle]).utf16.count
                        let candidate = NSMutableAttributedString(attributedString: wrappedText.attributedSubstring(from: NSRange(location: 0, length: length)))
                        candidate.append(NSAttributedString(string: "…", attributes: attributes))
                        if fits(candidate) {
                            low = middle
                        } else {
                            high = middle - 1
                        }
                    }
                    let length = String(characters[..<low]).utf16.count
                    let truncated = NSMutableAttributedString(attributedString: wrappedText.attributedSubstring(from: NSRange(location: 0, length: length)))
                    truncated.append(NSAttributedString(string: "…", attributes: attributes))
                    label.attributedStringValue = truncated
                }
            }
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderAndFill()
    }

    /// Fades the last lines of a text card when the text is longer than the card shows.
    private func updateTextFade() {
        guard let label = textLabel, let container = textContainer, container.bounds.height > 0 else { return }
        let full = label.attributedStringValue.boundingRect(
            with: NSSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        container.wantsLayer = true
        guard full > label.bounds.height + 1 else { container.layer?.mask = nil; return }
        let gradient = CAGradientLayer()
        gradient.frame = container.bounds
        gradient.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        gradient.locations = [0, 0.72, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        container.layer?.mask = gradient
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func buildLayout() {
        let accent = NordTheme.accent(for: item.kind)

        // Header
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        let badgePill = NSView()
        self.badgePill = badgePill
        badgePill.wantsLayer = true
        badgePill.layer?.backgroundColor = NSColor.clear.cgColor
        badgePill.translatesAutoresizingMaskIntoConstraints = false
        let badgeIcon = NSImageView()
        badgeIcon.image = NSImage(systemSymbolName: item.badgeSymbolName, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        badgeIcon.contentTintColor = accent
        badgeIcon.translatesAutoresizingMaskIntoConstraints = false
        let badge = NSTextField(labelWithString: "")
        if let customTitle = item.displayCustomTitle {
            badge.stringValue = customTitle
            badge.font = NordTheme.sansFont(size: 11, weight: .semibold)
            badge.textColor = NordTheme.primaryText
            badge.maximumNumberOfLines = 1
            badge.usesSingleLineMode = true
            badgePill.toolTip = customTitle
        } else {
            let labelColor = accent.withAlphaComponent(0.92)
            badge.attributedStringValue = NordTheme.trackedMicroLabel(item.isGIF ? "GIF" : item.badgeLabel, color: labelColor, size: 9.0)
        }
        badge.lineBreakMode = .byTruncatingTail
        badge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgePill.addSubview(badgeIcon)
        badgePill.addSubview(badge)
        NSLayoutConstraint.activate([
            badgeIcon.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor),
            badgeIcon.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor),
            badgeIcon.widthAnchor.constraint(equalToConstant: 12),
            badge.leadingAnchor.constraint(equalTo: badgeIcon.trailingAnchor, constant: 4),
            badge.trailingAnchor.constraint(equalTo: badgePill.trailingAnchor, constant: -6),
            badge.topAnchor.constraint(equalTo: badgePill.topAnchor, constant: 3),
            badge.bottomAnchor.constraint(equalTo: badgePill.bottomAnchor, constant: -3)
        ])

        let rightStack = NSStackView()
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 5
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        if let icon = MediaCache.shared.appIcon(bundleID: item.sourceBundleID) {
            let iv = NSImageView(image: icon)
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iv.widthAnchor.constraint(equalToConstant: 14),
                iv.heightAnchor.constraint(equalToConstant: 14)
            ])
            rightStack.addArrangedSubview(iv)
        }

        let timeLabel = NSTextField(labelWithString: ClipItem.relativeTime(from: item.updatedAt))
        timeLabel.font = NordTheme.monoFont(size: 9.5, weight: .regular)
        timeLabel.textColor = NordTheme.mutedText
        rightStack.addArrangedSubview(timeLabel)

        do {
            let shortcutPill = FirstClickView()
            shortcutPill.wantsLayer = true
            shortcutPill.layer?.cornerRadius = 5
            shortcutPill.layer?.borderWidth = 0.5
            shortcutPill.translatesAutoresizingMaskIntoConstraints = false

            let sc = NSTextField(labelWithString: "⌘\(index + 1)")
            sc.font = NordTheme.monoFont(size: 9.0, weight: .medium)
            sc.textColor = NordTheme.secondaryText
            sc.translatesAutoresizingMaskIntoConstraints = false
            shortcutPill.addSubview(sc)
            NSLayoutConstraint.activate([
                sc.leadingAnchor.constraint(equalTo: shortcutPill.leadingAnchor, constant: 4),
                sc.trailingAnchor.constraint(equalTo: shortcutPill.trailingAnchor, constant: -4),
                sc.topAnchor.constraint(equalTo: shortcutPill.topAnchor, constant: 1.5),
                sc.bottomAnchor.constraint(equalTo: shortcutPill.bottomAnchor, constant: -1.5)
            ])
            rightStack.addArrangedSubview(shortcutPill)
            self.shortcutPill = shortcutPill
            self.shortcutLabel = sc
            shortcutPill.isHidden = index >= 9
        }

        header.addSubview(badgePill)
        header.addSubview(rightStack)

        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 24),
            badgePill.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            badgePill.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            badgePill.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -6),
            rightStack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NordTheme.hairline.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        // Body
        let contentBody = buildBodyView()
        let body: NSView
        if item.kind == .code {
            let frame = NSView()
            frame.wantsLayer = true
            frame.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.16).cgColor
            frame.layer?.cornerRadius = 9
            let bar = NSView()
            bar.wantsLayer = true
            bar.layer?.backgroundColor = accent.withAlphaComponent(0.75).cgColor
            bar.layer?.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            contentBody.translatesAutoresizingMaskIntoConstraints = false
            frame.addSubview(contentBody)
            frame.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: 3),
                bar.topAnchor.constraint(equalTo: frame.topAnchor, constant: 7),
                bar.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -7),
                bar.widthAnchor.constraint(equalToConstant: 3),
                contentBody.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 7),
                contentBody.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -6),
                contentBody.topAnchor.constraint(equalTo: frame.topAnchor, constant: 6),
                contentBody.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -6)
            ])
            body = frame
        } else {
            body = contentBody
        }
        body.translatesAutoresizingMaskIntoConstraints = false
        body.wantsLayer = true
        body.clipsToBounds = true

        // Footer
        let footer = NSView()
        footerView = footer
        footer.translatesAutoresizingMaskIntoConstraints = false

        let statsLabel = NSTextField(labelWithString: item.kind == .link ? "" : item.statsSummary)
        statsLabelView = statsLabel
        statsLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        statsLabel.textColor = NordTheme.mutedText
        statsLabel.toolTip = statsLabel.stringValue.isEmpty ? nil : statsLabel.stringValue
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.cell?.truncatesLastVisibleLine = true
        statsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statsLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statsLabel.translatesAutoresizingMaskIntoConstraints = false

        quickActionsStack.orientation = .horizontal
        quickActionsStack.spacing = 4
        quickActionsStack.alignment = .centerY
        quickActionsStack.alphaValue = 0.0
        quickActionsStack.translatesAutoresizingMaskIntoConstraints = false

        let pasteBtn = CardActionButton(title: "Paste", symbolName: "arrow.turn.down.left", primary: true, tooltip: "Paste (↩)")
        pasteBtn.onClick = { [weak self] in self?.onPaste?(false) }
        let moreBtn = CardActionButton(title: nil, symbolName: "ellipsis", primary: false, tooltip: "More actions")
        moreBtn.onClick = { [weak self, weak moreBtn] in
            guard let self, let moreBtn else { return }
            self.showMoreActions(from: moreBtn)
        }
        quickActionsStack.spacing = 4
        quickActionsStack.addArrangedSubview(pasteBtn)
        quickActionsStack.addArrangedSubview(moreBtn)
        self.pasteButton = pasteBtn
        self.moreButton = moreBtn

        footer.addSubview(statsLabel)
        footer.addSubview(quickActionsStack)

        locationPill.wantsLayer = true
        locationPill.layer?.cornerRadius = 5
        locationPill.layer?.borderWidth = 0.5
        locationPill.translatesAutoresizingMaskIntoConstraints = false
        locationPill.isHidden = true
        locationLabel.font = NordTheme.sansFont(size: 9.0, weight: .medium)
        locationLabel.textColor = NordTheme.secondaryText
        locationLabel.lineBreakMode = .byTruncatingTail
        locationLabel.translatesAutoresizingMaskIntoConstraints = false
        locationPill.addSubview(locationLabel)
        footer.addSubview(locationPill)
        NSLayoutConstraint.activate([
            locationLabel.leadingAnchor.constraint(equalTo: locationPill.leadingAnchor, constant: 5),
            locationLabel.trailingAnchor.constraint(equalTo: locationPill.trailingAnchor, constant: -5),
            locationLabel.topAnchor.constraint(equalTo: locationPill.topAnchor, constant: 1.5),
            locationLabel.bottomAnchor.constraint(equalTo: locationPill.bottomAnchor, constant: -1.5),
            locationLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 96),
            locationPill.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        // A hidden location badge must not take space away from the footer metadata.
        locationConstraints = [
            locationPill.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor, constant: 6),
            locationPill.trailingAnchor.constraint(lessThanOrEqualTo: quickActionsStack.leadingAnchor, constant: -6)
        ]

        if item.isPinned {
            let pinIcon = NSImageView()
            let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            pinIcon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?.withSymbolConfiguration(cfg)
            pinIcon.contentTintColor = NordTheme.frostCyan
            pinIcon.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(pinIcon)
            pinIconView = pinIcon
            NSLayoutConstraint.activate([
                pinIcon.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                pinIcon.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                statsLabel.leadingAnchor.constraint(equalTo: pinIcon.trailingAnchor, constant: 4)
            ])
        } else {
            statsLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 28),
            statsLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: quickActionsStack.leadingAnchor, constant: -4),
            quickActionsStack.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            quickActionsStack.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        // Keep the website icon in the header so the full-width URL aligns with other cards.
        if let favicon = linkFavicon {
            rightStack.insertArrangedSubview(favicon, at: 0)
            NSLayoutConstraint.activate([
                favicon.widthAnchor.constraint(equalToConstant: 16),
                favicon.heightAnchor.constraint(equalToConstant: 16)
            ])
        }

        addSubview(body)
        addSubview(header)
        addSubview(divider)
        addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            divider.heightAnchor.constraint(equalToConstant: 1),

            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            body.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),

            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9)
        ])

        bodyTopBelowDivider = body.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8)
        bodyTopBelowChipRow = body.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6 + Self.chipRowHeight + 6)

        // Keyword chips and the OCR badge sit between the header divider and the body.
        if !item.keywords.isEmpty || !(item.ocrText ?? "").isEmpty {
            let row = buildKeywordChipRow()
            addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
                row.heightAnchor.constraint(equalToConstant: Self.chipRowHeight)
            ])
            chipRow = row
        }

        let hintLabel = NSTextField(labelWithString: "＋ Add title")
        hintLabel.font = NordTheme.sansFont(size: 10, weight: .medium)
        hintLabel.textColor = NordTheme.secondaryText
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        addTitleHint.appearance = NSAppearance(named: .darkAqua)
        addTitleHint.wantsLayer = true
        addTitleHint.layer?.cornerRadius = 5
        // Opaque so the hint stays legible when it floats over the card body on hover.
        addTitleHint.layer?.backgroundColor = NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.19, alpha: 0.96).cgColor
        addTitleHint.translatesAutoresizingMaskIntoConstraints = false
        addTitleHint.isHidden = true
        addTitleHint.toolTip = "Add a title and keywords (⌘R)"
        addTitleHint.addSubview(hintLabel)
        addSubview(addTitleHint, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            hintLabel.leadingAnchor.constraint(equalTo: addTitleHint.leadingAnchor, constant: 5),
            hintLabel.trailingAnchor.constraint(equalTo: addTitleHint.trailingAnchor, constant: -5),
            hintLabel.centerYAnchor.constraint(equalTo: addTitleHint.centerYAnchor),
            addTitleHint.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor),
            addTitleHint.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor),
            addTitleHint.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -6),
            addTitleHint.heightAnchor.constraint(equalToConstant: 20)
        ])

        updateLabelRow()
    }

    /// One row of keyword chips: as many as fit the card, then "+N". Never wraps.
    private func buildKeywordChipRow() -> NSView {
        let font = NordTheme.sansFont(size: 9.5, weight: .medium)
        let padding: CGFloat = 10
        let spacing: CGFloat = 4
        let hasOCR = !(item.ocrText ?? "").isEmpty
        let ocrWidth = hasOCR ? ceil(("OCR" as NSString).size(withAttributes: [.font: font]).width) + padding + spacing : 0
        let available = Self.cardSize.width - 24 - ocrWidth
        func chipWidth(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + padding
        }
        func overflowWidth(_ hidden: Int) -> CGFloat {
            hidden > 0 ? spacing + chipWidth("+\(hidden)") : 0
        }

        let keywords = item.keywords
        var shown = 0
        var used: CGFloat = 0
        for (index, keyword) in keywords.enumerated() {
            let next = used + (index > 0 ? spacing : 0) + chipWidth(keyword)
            guard next + overflowWidth(keywords.count - index - 1) <= available else { break }
            used = next
            shown = index + 1
        }

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = spacing
        row.translatesAutoresizingMaskIntoConstraints = false
        if hasOCR {
            row.addArrangedSubview(makeChip("OCR", font: font, maxTextWidth: nil))
        }
        if !keywords.isEmpty && shown == 0 {
            // Even the first keyword is too long: show it truncated next to the "+N" chip.
            let maxWidth = available - overflowWidth(keywords.count - 1) - padding
            row.addArrangedSubview(makeChip(keywords[0], font: font, maxTextWidth: maxWidth))
            shown = 1
        } else {
            for keyword in keywords.prefix(shown) {
                row.addArrangedSubview(makeChip(keyword, font: font, maxTextWidth: nil))
            }
        }
        if shown < keywords.count {
            row.addArrangedSubview(makeChip("+\(keywords.count - shown)", font: font, maxTextWidth: nil))
        }
        row.toolTip = keywords.joined(separator: ", ")
        return row
    }

    private func makeChip(_ text: String, font: NSFont, maxTextWidth: CGFloat?) -> NSView {
        let chip = AdaptiveFillView(fill: NordTheme.badgeFill, cornerRadius: 5)
        chip.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = NordTheme.secondaryText
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(label)
        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: chip.centerYAnchor)
        ])
        if let maxTextWidth {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(lessThanOrEqualToConstant: max(20, maxTextWidth)).isActive = true
        }
        return chip
    }

    /// Shows the hover hint and moves the body down when the label row is in use.
    private func updateLabelRow() {
        let showHint = showsAddTitleAffordance && !item.hasLabels
        let hintVisible = showHint && isHovered
        addTitleHint.isHidden = !hintVisible
        // The hint covers the header's type label; the footer stays as it is.
        badgePill?.alphaValue = hintVisible ? 0 : 1
        let reserve = chipRow != nil
        if reserve {
            bodyTopBelowDivider?.isActive = false
            bodyTopBelowChipRow?.isActive = true
        } else {
            bodyTopBelowChipRow?.isActive = false
            bodyTopBelowDivider?.isActive = true
        }
        swatchHeight?.constant = reserve ? 44 : 72
    }

    /// True when the click lands on the badge pill, the keyword chips, or the visible "Add title" hint.
    private func isLabelArea(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        let areas = [badgePill, chipRow, addTitleHint].compactMap { $0 }.filter { !$0.isHidden }
        return areas.contains { $0.convert($0.bounds, to: self).contains(point) }
    }

    private func isKeywordArea(_ event: NSEvent) -> Bool {
        guard let chipRow, !chipRow.isHidden else { return false }
        return chipRow.convert(chipRow.bounds, to: self).contains(convert(event.locationInWindow, from: nil))
    }

    private func beginTitleEdit(save: @escaping (String?) -> Void) {
        guard titleField == nil, let badgePill else { return }
        let field = TitleEditField(string: item.displayCustomTitle ?? "")
        field.font = NordTheme.sansFont(size: 11, weight: .semibold)
        field.placeholderString = "Title"
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.white.withAlphaComponent(0.10)
        field.textColor = NordTheme.primaryText
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = 5
        field.layer?.cornerCurve = .continuous
        field.translatesAutoresizingMaskIntoConstraints = false
        field.onFinish = { [weak self] text, commit in
            guard let self else { return }
            self.endTitleEdit()
            if commit {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != (self.item.displayCustomTitle ?? "") { save(trimmed.isEmpty ? nil : trimmed) }
            }
        }
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor),
            field.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor),
            field.widthAnchor.constraint(equalToConstant: 140),
            field.heightAnchor.constraint(equalToConstant: 20)
        ])
        badgePill.alphaValue = 0
        addTitleHint.isHidden = true
        titleField = field
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func endTitleEdit() {
        titleField?.removeFromSuperview()
        titleField = nil
        updateLabelRow()
        window?.makeFirstResponder(window?.contentView)
    }

    private func buildBodyView() -> NSView {
        switch item.kind {
        case .color:
            return buildColorBody()
        case .code:
            return buildCodeBody()
        case .link:
            return buildLinkBody()
        case .image:
            return buildImageBody()
        case .file:
            return buildFileBody()
        case .text:
            return buildTextBody()
        }
    }

    private func buildColorBody() -> NSView {
        let container = NSView()
        let swatch = NSView()
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 9
        swatch.layer?.cornerCurve = .continuous
        swatch.layer?.borderWidth = 1
        swatch.layer?.borderColor = NordTheme.cardBorderIdle.cgColor
        if let parsed = ColorParser.parse(item.textContent) {
            swatch.layer?.backgroundColor = NSColor(
                calibratedRed: parsed.red,
                green: parsed.green,
                blue: parsed.blue,
                alpha: parsed.alpha
            ).cgColor
        } else {
            swatch.layer?.backgroundColor = NordTheme.color(hex: item.colorHex ?? "#88C0D0").cgColor
        }
        swatch.translatesAutoresizingMaskIntoConstraints = false

        let hexLabel = NSTextField(labelWithString: item.colorHex ?? item.title)
        hexLabel.font = NordTheme.monoFont(size: 15, weight: .semibold)
        hexLabel.textColor = NordTheme.primaryText
        hexLabel.translatesAutoresizingMaskIntoConstraints = false

        let rgbLabel = NSTextField(labelWithString: item.subtitle)
        rgbLabel.font = NordTheme.monoFont(size: 10.5, weight: .regular)
        rgbLabel.textColor = NordTheme.secondaryText
        rgbLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(swatch)
        container.addSubview(hexLabel)
        container.addSubview(rgbLabel)

        let swatchHeight = swatch.heightAnchor.constraint(equalToConstant: 72)
        self.swatchHeight = swatchHeight
        NSLayoutConstraint.activate([
            swatch.topAnchor.constraint(equalTo: container.topAnchor),
            swatch.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            swatch.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            swatchHeight,

            hexLabel.topAnchor.constraint(equalTo: swatch.bottomAnchor, constant: 8),
            hexLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hexLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            rgbLabel.topAnchor.constraint(equalTo: hexLabel.bottomAnchor, constant: 2),
            rgbLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rgbLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        return container
    }

    private func buildCodeBody() -> NSView {
        let box = AdaptiveFillView(fill: NordTheme.codeWellFill, cornerRadius: 10)
        box.layer?.cornerRadius = 9
        box.layer?.cornerCurve = .continuous
        box.layer?.borderWidth = 0.75
        box.layer?.borderColor = NordTheme.hairline.cgColor

        let rawPreview = maskSecrets ? SecretMasker.maskPreview(item.textContent).display : item.textContent
        let snippet = String(rawPreview.prefix(380))
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = NordTheme.highlightCode(snippet, fontSize: 10.2)
        label.maximumNumberOfLines = 7
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = 196
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        label.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            label.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor, constant: -6)
        ])
        return box
    }

    private func buildLinkBody() -> NSView {
        let container = NSView()
        let raw = item.textContent
        let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let host = item.urlHost ?? url?.host ?? raw

        let favicon = FaviconView(host: url?.host ?? host)
        favicon.translatesAutoresizingMaskIntoConstraints = false
        linkFavicon = favicon

        let displayed = maskSecrets ? SecretMasker.maskPreview(raw).display : raw
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        para.lineBreakMode = .byCharWrapping
        wrappedText = NSAttributedString(string: displayed, attributes: [
            .font: NordTheme.sansFont(size: 12.5, weight: .medium),
            .foregroundColor: NordTheme.primaryText,
            .paragraphStyle: para
        ])

        let detail = NSTextField(wrappingLabelWithString: "")
        detail.attributedStringValue = wrappedText
        detail.maximumNumberOfLines = 0
        detail.lineBreakMode = .byCharWrapping
        detail.cell?.wraps = true
        detail.cell?.isScrollable = false
        detail.preferredMaxLayoutWidth = 212
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        detail.translatesAutoresizingMaskIntoConstraints = false
        detail.toolTip = displayed
        container.toolTip = displayed
        wrappedLabel = detail

        container.addSubview(detail)
        NSLayoutConstraint.activate([
            detail.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            detail.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detail.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])
        return container
    }

    private func buildImageBody() -> NSView {
        // The picture sits directly on the card surface; layout() sizes it to the picture itself.
        let container = NSView()
        let imgView = NSImageView()
        previewImageView = imgView
        imgView.imageScaling = .scaleProportionallyUpOrDown
        imgView.wantsLayer = true
        imgView.layer?.cornerRadius = 6
        imgView.layer?.cornerCurve = .continuous
        imgView.layer?.masksToBounds = true
        imgView.animates = item.isGIF
        imgView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(imgView)
        let width = imgView.widthAnchor.constraint(equalToConstant: 0)
        let height = imgView.heightAnchor.constraint(equalToConstant: 0)
        imageWidth = width
        imageHeight = height
        NSLayoutConstraint.activate([
            imgView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            imgView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            width, height
        ])

        // GIFs load the original file so NSImageView can animate every frame.
        if let path = item.isGIF ? item.imagePath : (item.thumbnailPath ?? item.imagePath) {
            MediaCache.shared.loadThumbnail(path: path) { [weak self, weak imgView] img in
                guard let self, let imgView, let img else { return }
                imgView.image = img
                if self.item.isGIF {
                    imgView.animates = self.isOnscreen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                }
                // A hairline separates opaque white or black pictures from the card.
                // Transparent pictures keep their own outline without a surrounding rectangle.
                var opaque = true
                if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo),
                   let sample = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    sample.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
                    if let data = sample.data {
                        let pixels = data.bindMemory(to: UInt8.self, capacity: 16 * 64)
                        for pixel in 0..<256 where pixels[pixel * 4 + 3] < 250 {
                            opaque = false
                            break
                        }
                    }
                }
                imgView.layer?.borderWidth = opaque ? 0.75 : 0
                self.updateBorderAndFill()
                self.needsLayout = true
            }
        }
        return container
    }

    private func buildFileBody() -> NSView {
        let container = NSView()
        let firstPath = item.filePaths.first ?? ""
        let icon = firstPath.isEmpty ? NSImage(systemSymbolName: "doc", accessibilityDescription: nil) : NSWorkspace.shared.icon(forFile: firstPath)
        let iv = NSImageView()
        iv.image = icon
        iv.imageScaling = .scaleProportionallyDown
        iv.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: item.title)
        nameLabel.font = NordTheme.sansFont(size: 12.5, weight: .semibold)
        nameLabel.textColor = NordTheme.primaryText
        nameLabel.maximumNumberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.toolTip = item.title
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        let fullPath = item.filePaths.isEmpty ? item.subtitle : item.filePaths.joined(separator: "\n")
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        para.lineBreakMode = .byCharWrapping
        wrappedText = NSAttributedString(string: fullPath, attributes: [
            .font: NordTheme.monoFont(size: 10.5, weight: .regular),
            .foregroundColor: NordTheme.secondaryText,
            .paragraphStyle: para
        ])
        let pathLabel = NSTextField(wrappingLabelWithString: "")
        pathLabel.attributedStringValue = wrappedText
        pathLabel.maximumNumberOfLines = 0
        pathLabel.lineBreakMode = .byCharWrapping
        pathLabel.cell?.wraps = true
        pathLabel.cell?.isScrollable = false
        pathLabel.preferredMaxLayoutWidth = 212
        pathLabel.toolTip = fullPath
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        wrappedLabel = pathLabel
        container.toolTip = fullPath

        container.addSubview(iv)
        container.addSubview(nameLabel)
        container.addSubview(pathLabel)
        NSLayoutConstraint.activate([
            iv.topAnchor.constraint(equalTo: container.topAnchor),
            iv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            iv.widthAnchor.constraint(equalToConstant: 20),
            iv.heightAnchor.constraint(equalToConstant: 20),

            nameLabel.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: iv.centerYAnchor),

            pathLabel.topAnchor.constraint(equalTo: iv.bottomAnchor, constant: 8),
            pathLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            pathLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pathLabel.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])
        return container
    }

    private func buildTextBody() -> NSView {
        let container = NSView()
        let masked: (display: String, wasMasked: Bool) = maskSecrets ? SecretMasker.maskPreview(item.textContent) : (display: item.textContent, wasMasked: false)

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = NSAttributedString(string: String(masked.display.prefix(600)), attributes: [
            .font: NordTheme.sansFont(size: 13, weight: .regular),
            .foregroundColor: NordTheme.primaryText.withAlphaComponent(0.92),
            .paragraphStyle: para
        ])
        label.maximumNumberOfLines = 7
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = 212
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            label.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])
        textLabel = label
        textContainer = container

        if masked.wasMasked {
            let badge = NSTextField(labelWithString: "MASKED")
            badge.font = NordTheme.monoFont(size: 8.5, weight: .bold)
            badge.textColor = NordTheme.amber
            badge.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                badge.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        return container
    }

    private func showMoreActions(from anchor: NSView) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add("Copy  ⌘C", #selector(menuCopy))
        if canEditContent {
            add("Edit  ⌘E", #selector(menuEditContent))
        }
        if item.kind == .image {
            add("Edit / Annotate", #selector(menuEditImage))
            add("Copy Text (OCR)", #selector(menuOCRImage))
        }
        add("Transform  ⌘K", #selector(menuTransform))
        add("Quick Preview  Space", #selector(menuPreview))
        if onAddToPasteQueue != nil { add("Add to Paste Queue", #selector(menuAddToQueue)) }
        if onJumpToOriginal != nil {
            add("Show in Original List  ⌘G", #selector(menuJumpToOriginal))
        }
        addOpenItems(to: menu)
        menu.addItem(.separator())
        add(item.hasLabels ? "Edit Title & Keywords  ⌘R" : "Add Title & Keywords  ⌘R", #selector(menuEditLabels))
        add("Delete", #selector(menuDelete))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    @objc private func menuCopy() { onCopy?() }

    public func showCopied() {
        copyFeedbackGeneration += 1
        isShowingCopied = true
        let generation = copyFeedbackGeneration
        pasteButton?.showCopied()
        quickActionsStack.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.copyFeedbackGeneration == generation else { return }
            self.isShowingCopied = false
            self.updateActionsVisibility()
        }
    }

    // MARK: - Interaction

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBorderAndFill()
        updateLabelRow()
        animateHoverTransform(lifted: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            quickActionsStack.animator().alphaValue = 1.0
        }
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateBorderAndFill()
        updateLabelRow()
        animateHoverTransform(lifted: false)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            if !isShowingCopied && !isSelected { quickActionsStack.animator().alphaValue = 0.0 }
        }
    }

    private func animateHoverTransform(lifted: Bool) {
        // Standing rule: hover never shifts content position; feedback uses fill, border, and shadow only.
        guard let layer else { return }
        layer.removeAnimation(forKey: "cardHoverLift")
        if !CATransform3DIsIdentity(layer.transform) {
            layer.transform = CATransform3DIdentity
        }
        _ = lifted
    }

#if DEBUG
    public func auditSetHovered(_ hovered: Bool) {
        isHovered = hovered
        updateBorderAndFill()
        updateLabelRow()
        quickActionsStack.alphaValue = (hovered || isSelected) ? 1.0 : 0.0
    }
#endif

    public override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.shift) {
            dragStartPoint = nil
            pendingClickPaste = nil
            if flags.contains(.command) { onToggleSelect?() } else { onExtendSelect?() }
            return
        }
        // A single click on the badge or keywords opens the label editor instead of selecting or dragging;
        // a double click still pastes.
        if event.clickCount == 1, isLabelArea(event), onSaveTitle != nil || onEditLabels != nil {
            dragStartPoint = nil
            pendingClickPaste = nil
            // The title slot edits in place; keyword chips still open the full label editor.
            if let onSaveTitle, !isKeywordArea(event) {
                beginTitleEdit(save: onSaveTitle)
            } else {
                onEditLabels?()
            }
            return
        }
        dragStartPoint = event.locationInWindow
        didStartDrag = false
        if event.clickCount >= 2 {
            pendingClickPaste = nil
            onPaste?(false)
            return
        }
        // Defer click actions to mouseUp so a press-and-drag can start a drag instead.
        // A plain click inside a multi-selection narrows it to this card rather than pasting all of it.
        if isSelected && !isInMultiSelection {
            pendingClickPaste = false
        } else {
            pendingClickPaste = nil
            onSelect?()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartPoint, !didStartDrag else { return }
        let dx = event.locationInWindow.x - start.x
        let dy = event.locationInWindow.y - start.y
        if (dx * dx + dy * dy).squareRoot() >= 3.5 {
            didStartDrag = true
            pendingClickPaste = nil
            beginCardDrag(with: event)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        defer {
            dragStartPoint = nil
            pendingClickPaste = nil
        }
        guard !didStartDrag, let shift = pendingClickPaste else { return }
        onPaste?(shift)
    }

    private var isInMultiSelection: Bool {
        (actionTargetsProvider?().count ?? 1) > 1
    }

    public override func rightMouseDown(with event: NSEvent) {
        // Right-clicking a card in the multi-selection keeps the selection for the bulk actions.
        if !(isSelected && isInMultiSelection) { onSelect?() }
        let targets = actionTargetsProvider?() ?? [item]
        if targets.count > 1 {
            showBulkMenu(for: targets, with: event)
            return
        }
        let menu = NSMenu()
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(menuPaste), keyEquivalent: "")
        pasteItem.target = self
        menu.addItem(pasteItem)

        let plainItem = NSMenuItem(title: "Paste as Plain Text", action: #selector(menuPastePlain), keyEquivalent: "")
        plainItem.target = self
        menu.addItem(plainItem)

        menu.addItem(.separator())

        let previewItem = NSMenuItem(title: "Quick Preview (Space)", action: #selector(menuPreview), keyEquivalent: "")
        previewItem.target = self
        menu.addItem(previewItem)

        if onJumpToOriginal != nil {
            let jumpItem = NSMenuItem(title: "Show in Original List  ⌘G", action: #selector(menuJumpToOriginal), keyEquivalent: "")
            jumpItem.target = self
            menu.addItem(jumpItem)
        }

        addOpenItems(to: menu)

        if canEditContent {
            let editContent = NSMenuItem(title: "Edit  ⌘E", action: #selector(menuEditContent), keyEquivalent: ""); editContent.target = self; menu.addItem(editContent)
        }
        if item.kind == .image {
            let edit = NSMenuItem(title: "Edit / Annotate", action: #selector(menuEditImage), keyEquivalent: ""); edit.target = self; menu.addItem(edit)
            let ocr = NSMenuItem(title: "Copy Text (OCR)", action: #selector(menuOCRImage), keyEquivalent: ""); ocr.target = self; menu.addItem(ocr)
        }
        let transformItem = NSMenuItem(title: "Transform… (⌘K)", action: #selector(menuTransform), keyEquivalent: "")
        transformItem.target = self
        menu.addItem(transformItem)

        if onEditLabels != nil {
            let labelsItem = NSMenuItem(title: "Rename & Keywords… (⌘R)", action: #selector(menuEditLabels), keyEquivalent: "")
            labelsItem.target = self
            menu.addItem(labelsItem)
        }
        if item.hasLabels && onClearLabels != nil {
            let clearItem = NSMenuItem(title: "Remove Title & Keywords", action: #selector(menuClearLabels), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }

        addPinboardItems(to: menu, targets: [item], allowsReorder: true)

        menu.addItem(.separator())
        let delItem = NSMenuItem(title: "Delete", action: #selector(menuDelete), keyEquivalent: "")
        delItem.target = self
        menu.addItem(delItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    /// Actions that apply to every selected clip at once.
    private func showBulkMenu(for targets: [ClipItem], with event: NSEvent) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        add("Paste \(targets.count) Items", #selector(menuPaste))
        add("Paste \(targets.count) Items as Plain Text", #selector(menuPastePlain))
        add("Copy \(targets.count) Items", #selector(menuCopy))
        menu.addItem(.separator())
        addPinboardItems(to: menu, targets: targets, allowsReorder: false)
        menu.addItem(.separator())
        add("Delete \(targets.count) Items", #selector(menuDelete))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    /// "Pinboards" toggles membership; inside a pinboard tab, "Move Left", "Move Right" and "Move to Pinboard" follow.
    private func addPinboardItems(to menu: NSMenu, targets: [ClipItem], allowsReorder: Bool) {
        let boards = pinboardsProvider?() ?? []
        guard !boards.isEmpty else { return }
        let sub = NSMenu()
        for board in boards {
            let mi = NSMenuItem(title: board.name, action: #selector(menuTogglePinboard(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = board.id
            let pinned = targets.filter { $0.pinboardIDs.contains(board.id) }.count
            mi.state = pinned == 0 ? .off : (pinned == targets.count ? .on : .mixed)
            sub.addItem(mi)
        }
        let pinRoot = NSMenuItem(title: "Pinboards", action: nil, keyEquivalent: "")
        pinRoot.submenu = sub
        menu.addItem(pinRoot)

        guard let activeID = activePinboardProvider?() else { return }
        if allowsReorder, onMoveInPinboard != nil {
            let left = NSMenuItem(title: "Move Left", action: #selector(menuMoveLeft), keyEquivalent: "")
            left.target = self
            menu.addItem(left)
            let right = NSMenuItem(title: "Move Right", action: #selector(menuMoveRight), keyEquivalent: "")
            right.target = self
            menu.addItem(right)
        }
        let others = boards.filter { $0.id != activeID }
        guard onMoveToPinboard != nil, !others.isEmpty else { return }
        let moveMenu = NSMenu()
        for board in others {
            let mi = NSMenuItem(title: board.name, action: #selector(menuMoveToPinboard(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = board.id
            moveMenu.addItem(mi)
        }
        let moveRoot = NSMenuItem(title: "Move to Pinboard", action: nil, keyEquivalent: "")
        moveRoot.submenu = moveMenu
        menu.addItem(moveRoot)
    }

    @objc private func menuMoveLeft() { onMoveInPinboard?(-1) }
    @objc private func menuMoveRight() { onMoveInPinboard?(1) }
    @objc private func menuMoveToPinboard(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onMoveToPinboard?(id) }
    }

    private var canEditContent: Bool {
        onEditContent != nil && item.isContentEditable
    }

    @objc private func menuEditContent() { onEditContent?() }
    @objc private func menuEditImage() { onEditImage?() }
    @objc private func menuOCRImage() { onOCRImage?() }
    @objc private func menuPaste() { onPaste?(false) }
    @objc private func menuPastePlain() { onPaste?(true) }
    @objc private func menuAddToQueue() { onAddToPasteQueue?() }
    @objc private func menuPreview() { onPreview?() }
    @objc private func menuJumpToOriginal() { onJumpToOriginal?() }
    @objc private func menuOpen() { onOpen?() }
    @objc private func menuOpenWith(_ sender: NSMenuItem) {
        if let appURL = sender.representedObject as? URL { onOpenWith?(appURL) }
    }

    /// Adds "Open …" and, when the target exists, an "Open With" submenu of apps that can open it.
    private func addOpenItems(to menu: NSMenu) {
        guard onOpen != nil else { return }
        let resolution = ClipOpenTarget.resolve(for: item)
        guard resolution != .unsupported else { return }
        let title: String
        switch item.kind {
        case .link: title = "Open in Browser (⌘O)"
        case .image: title = "Open Image (⌘O)"
        default: title = "Open File (⌘O)"
        }
        let open = NSMenuItem(title: title, action: #selector(menuOpen), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        guard onOpenWith != nil, let url = resolution.openableURL else { return }
        let workspace = NSWorkspace.shared
        let defaultApp = workspace.urlForApplication(toOpen: url)
        let apps = workspace.urlsForApplications(toOpen: url)
            .map { (url: $0, name: FileManager.default.displayName(atPath: $0.path)) }
            .sorted { lhs, rhs in
                if (lhs.url == defaultApp) != (rhs.url == defaultApp) { return lhs.url == defaultApp }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        guard !apps.isEmpty else { return }
        let submenu = NSMenu()
        for app in apps {
            let entry = NSMenuItem(title: app.name, action: #selector(menuOpenWith(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = app.url
            let icon = workspace.icon(forFile: app.url.path)
            icon.size = NSSize(width: 16, height: 16)
            entry.image = icon
            submenu.addItem(entry)
        }
        let root = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        root.submenu = submenu
        menu.addItem(root)
    }
    @objc private func menuTransform() { onTransform?() }
    @objc private func menuDelete() { onDelete?() }
    @objc private func menuEditLabels() { onEditLabels?() }
    @objc private func menuClearLabels() { onClearLabels?() }
    @objc private func menuTogglePinboard(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            onTogglePinboard?(id)
        }
    }

    private func updateBorderAndFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            specularLine.backgroundColor = NordTheme.specularTop.cgColor
            multiSelectBadge.isHidden = !isMultiSelected
            multiSelectBadge.contentTintColor = NordTheme.appleBlue
            shortcutPill?.isHidden = isMultiSelected || index >= 9
            for pill in [shortcutPill, locationPill].compactMap({ $0 }) {
                pill.layer?.backgroundColor = NordTheme.badgeFill.cgColor
                pill.layer?.borderColor = NordTheme.hairline.cgColor
            }
            previewImageView?.layer?.borderColor = NordTheme.mutedText.withAlphaComponent(0.35).cgColor

            layer?.shadowColor = NordTheme.shadowTint.cgColor
            if isSelected || isMultiSelected {
                layer?.backgroundColor = NordTheme.cardSelected.cgColor
                layer?.borderColor = NordTheme.cardBorderSelected.cgColor
                layer?.borderWidth = 2.0
                layer?.shadowOpacity = 0.28
                layer?.shadowRadius = 10
                layer?.shadowOffset = CGSize(width: 0, height: -3)
            } else if isHovered {
                layer?.backgroundColor = NordTheme.cardHover.cgColor
                layer?.borderColor = NordTheme.cardBorderHover.cgColor
                layer?.borderWidth = 1.0
                layer?.shadowOpacity = 0.34
                layer?.shadowRadius = 12
                layer?.shadowOffset = CGSize(width: 0, height: -4)
            } else {
                layer?.backgroundColor = NordTheme.cardIdle.cgColor
                layer?.borderColor = NordTheme.cardBorderIdle.cgColor
                layer?.borderWidth = 1.0
                layer?.shadowOpacity = 0.16
                layer?.shadowRadius = 6
                layer?.shadowOffset = CGSize(width: 0, height: -2)
            }
        }
    }
}
