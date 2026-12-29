import AppKit
import ClipdeckCore

/// Smoked-glass popover for renaming, reordering, recoloring, and deleting pinboards.
final class PinboardEditorController: NSObject, NSTextFieldDelegate {
    static let palette = ["#88C0D0", "#81A1C1", "#5E81AC", "#D08770", "#A3BE8C", "#EBCB8B", "#B48EAD", "#BF616A"]

    private let store: DatabaseStore
    private let onChange: () -> Void
    private let popover = NSPopover()
    private let stack = NSStackView()
    private let addField = NSTextField()

    var isShown: Bool { popover.isShown }
    var windowFrame: NSRect { popover.contentViewController?.view.window?.frame ?? .zero }

    init(store: DatabaseStore, onChange: @escaping () -> Void) {
        self.store = store
        self.onChange = onChange
        super.init()
        popover.behavior = .transient
        popover.animates = false
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
        root.wantsLayer = true
        root.appearance = NSAppearance(named: .darkAqua)
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.96).cgColor

        let title = NSTextField(labelWithString: "PINBOARDS")
        title.font = NordTheme.monoFont(size: 10, weight: .semibold)
        title.textColor = NordTheme.mutedText
        title.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        addField.placeholderString = "New pinboard"
        addField.focusRingType = .none
        addField.font = NordTheme.sansFont(size: 12, weight: .regular)
        addField.delegate = self
        addField.translatesAutoresizingMaskIntoConstraints = false

        let addButton = squareButton(symbol: "plus", tooltip: "Add pinboard")
        addButton.target = self
        addButton.action = #selector(addPinboard)

        root.addSubview(title)
        root.addSubview(stack)
        root.addSubview(addField)
        root.addSubview(addButton)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            addField.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 10),
            addField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            addField.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -6),
            addField.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            addField.heightAnchor.constraint(equalToConstant: 22),
            addButton.centerYAnchor.constraint(equalTo: addField.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            root.widthAnchor.constraint(equalToConstant: 320)
        ])
        vc.view = root
        popover.contentViewController = vc
    }

    func toggle(relativeTo view: NSView) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        rebuild()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func close() {
        if popover.isShown { popover.performClose(nil) }
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let boards = (try? store.listPinboards()) ?? []
        for (index, board) in boards.enumerated() {
            stack.addArrangedSubview(row(for: board, index: index, count: boards.count))
        }
    }

    private func row(for board: Pinboard, index: Int, count: Int) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSButton(title: "", target: self, action: #selector(cycleColor(_:)))
        dot.isBordered = false
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NordTheme.color(hex: board.colorHex).cgColor
        dot.layer?.cornerRadius = 5
        dot.identifier = NSUserInterfaceItemIdentifier(board.id)
        dot.toolTip = "Change color"
        dot.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(string: board.name)
        name.font = NordTheme.sansFont(size: 12, weight: .medium)
        name.isBordered = false
        name.focusRingType = .none
        name.drawsBackground = false
        name.textColor = NordTheme.primaryText
        name.delegate = self
        name.identifier = NSUserInterfaceItemIdentifier(board.id)
        name.translatesAutoresizingMaskIntoConstraints = false

        let up = squareButton(symbol: "arrow.up", tooltip: "Move up")
        up.identifier = NSUserInterfaceItemIdentifier(board.id)
        up.target = self
        up.action = #selector(moveUp(_:))
        up.isEnabled = index > 0

        let down = squareButton(symbol: "arrow.down", tooltip: "Move down")
        down.identifier = NSUserInterfaceItemIdentifier(board.id)
        down.target = self
        down.action = #selector(moveDown(_:))
        down.isEnabled = index < count - 1

        let del = squareButton(symbol: "xmark", tooltip: "Delete pinboard")
        del.identifier = NSUserInterfaceItemIdentifier(board.id)
        del.target = self
        del.action = #selector(deleteBoard(_:))

        for v in [dot, name, up, down, del] { row.addSubview(v) }
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: 296),
            row.heightAnchor.constraint(equalToConstant: 26),
            dot.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 2),
            dot.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            name.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            name.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            name.trailingAnchor.constraint(equalTo: up.leadingAnchor, constant: -8),
            up.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            down.leadingAnchor.constraint(equalTo: up.trailingAnchor, constant: 4),
            down.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            del.leadingAnchor.constraint(equalTo: down.trailingAnchor, constant: 4),
            del.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            del.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func squareButton(symbol: String, tooltip: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        let b = NSButton(image: image ?? NSImage(), target: nil, action: nil)
        b.bezelStyle = .regularSquare
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        b.layer?.cornerRadius = 6
        b.contentTintColor = NordTheme.primaryText
        b.toolTip = tooltip
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 22),
            b.heightAnchor.constraint(equalToConstant: 22)
        ])
        return b
    }

    @objc private func moveUp(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        try? store.movePinboard(id: id, by: -1)
        changed()
    }

    @objc private func moveDown(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        try? store.movePinboard(id: id, by: 1)
        changed()
    }

    @objc private func deleteBoard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        try? store.deletePinboard(id: id)
        changed()
    }

    @objc private func cycleColor(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let board = (try? store.listPinboards())?.first(where: { $0.id == id }) else { return }
        let palette = Self.palette
        let next = ((palette.firstIndex(of: board.colorHex.uppercased()) ?? palette.firstIndex(of: board.colorHex) ?? -1) + 1) % palette.count
        try? store.setPinboardColor(id: id, colorHex: palette[next])
        changed()
    }

    @objc private func addPinboard() {
        let name = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let count = (try? store.listPinboards().count) ?? 0
        _ = try? store.createPinboard(name: name, colorHex: Self.palette[count % Self.palette.count])
        addField.stringValue = ""
        changed()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if control === addField {
                addPinboard()
            } else if let field = control as? NSTextField, let id = field.identifier?.rawValue {
                commitRename(field, id: id)
            }
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field !== addField, let id = field.identifier?.rawValue else { return }
        commitRename(field, id: id)
    }

    private func commitRename(_ field: NSTextField, id: String) {
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try? store.renamePinboard(id: id, name: name)
        onChange()
    }

    private func changed() {
        rebuild()
        onChange()
    }
}
