import AppKit
import ClipdeckCore

/// Dropdown list of suggested search filters and recent searches anchored under the search pill.
final class SearchSuggestionListView: NSView {
    enum Entry: Equatable {
        case filter(SearchFilterSuggestion)
        case recent(String)

        var title: String {
            switch self {
            case .filter(let suggestion): return suggestion.title
            case .recent(let query): return query
            }
        }

        var subtitle: String {
            switch self {
            case .filter(.kind): return "Type"
            case .filter(.sourceApp): return "App"
            case .filter(.dateRange): return "Date"
            case .recent: return "Recent"
            }
        }

        var symbolName: String {
            switch self {
            case .filter(.kind(let kind)):
                switch kind {
                case .text: return "doc.text"
                case .code: return "chevron.left.forwardslash.chevron.right"
                case .link: return "link"
                case .image: return "photo"
                case .color: return "paintpalette"
                case .file: return "doc"
                }
            case .filter(.sourceApp): return "app.badge"
            case .filter(.dateRange): return "calendar"
            case .recent: return "clock.arrow.circlepath"
            }
        }
    }

    var onSelect: ((Entry) -> Void)?
    private(set) var entries: [Entry] = []
    private(set) var selectedIndex: Int = 0
    private let stack = NSStackView()
    private var rowViews: [RowView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        // The list is always dark, so its adaptive text colours must resolve for a dark surface in light mode too.
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.16, alpha: 0.98).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(entries: [Entry]) {
        self.entries = Array(entries.prefix(8))
        selectedIndex = 0
        for row in rowViews {
            stack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rowViews = []

        for (index, entry) in self.entries.enumerated() {
            let row = RowView(entry: entry)
            row.onClick = { [weak self] in
                self?.selectedIndex = index
                self?.onSelect?(entry)
            }
            row.onHover = { [weak self] in
                self?.select(index: index)
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true
            rowViews.append(row)
        }
        refreshSelection()
        isHidden = self.entries.isEmpty
    }

    var selectedEntry: Entry? {
        guard selectedIndex >= 0, selectedIndex < entries.count else { return nil }
        return entries[selectedIndex]
    }

    func moveSelection(delta: Int) {
        guard !entries.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + entries.count) % entries.count
        refreshSelection()
    }

    private func select(index: Int) {
        guard index >= 0, index < entries.count else { return }
        selectedIndex = index
        refreshSelection()
    }

    private func refreshSelection() {
        for (i, row) in rowViews.enumerated() {
            row.isHighlighted = (i == selectedIndex)
        }
    }

    private final class RowView: NSView {
        var onClick: (() -> Void)?
        var onHover: (() -> Void)?
        var isHighlighted = false {
            didSet {
                layer?.backgroundColor = isHighlighted
                    ? NSColor.white.withAlphaComponent(0.12).cgColor
                    : NSColor.clear.cgColor
            }
        }

        init(entry: Entry) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 6

            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil)
            icon.contentTintColor = NordTheme.secondaryText
            icon.translatesAutoresizingMaskIntoConstraints = false

            let title = NSTextField(labelWithString: entry.title)
            title.font = NordTheme.sansFont(size: 12, weight: .medium)
            title.textColor = NordTheme.primaryText
            title.lineBreakMode = .byTruncatingTail
            title.translatesAutoresizingMaskIntoConstraints = false

            let badge = NSTextField(labelWithString: entry.subtitle)
            badge.font = NordTheme.sansFont(size: 10, weight: .medium)
            badge.textColor = NordTheme.secondaryText
            badge.translatesAutoresizingMaskIntoConstraints = false

            addSubview(icon)
            addSubview(title)
            addSubview(badge)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 26),
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 14),
                icon.heightAnchor.constraint(equalToConstant: 14),
                title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                title.centerYAnchor.constraint(equalTo: centerYAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -8),
                badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                badge.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        override func mouseEntered(with event: NSEvent) { onHover?() }
        override func mouseDown(with event: NSEvent) { onClick?() }
    }
}
