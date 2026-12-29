import AppKit

/// Inline title field: Return commits, Escape cancels, losing focus commits.
final class TitleEditField: NSTextField, NSTextFieldDelegate {
    var onFinish: ((String, Bool) -> Void)?
    private var finished = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        delegate = self
    }

    convenience init(string: String) {
        self.init(frame: .zero)
        stringValue = string
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func finish(_ commit: Bool) {
        guard !finished else { return }
        finished = true
        onFinish?(stringValue, commit)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { finish(true); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { finish(false); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finish(true)
    }
}
