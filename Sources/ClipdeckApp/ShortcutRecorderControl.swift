import AppKit
import ClipdeckCore

final class ShortcutRecorderControl: NSControl {
    var shortcut: CaptureShortcut { didSet { needsDisplay = true } }
    var onRecordingStateChanged: ((Bool) -> Void)?
    var onKeyRecorded: ((UInt32, UInt32) -> Void)?
    var onClear: (() -> Void)?
    private var monitor: Any?
    private(set) var isRecording = false
    init(shortcut: CaptureShortcut) { self.shortcut = shortcut; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false; widthAnchor.constraint(equalToConstant: 128).isActive = true; heightAnchor.constraint(equalToConstant: 28).isActive = true }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 6, yRadius: 6)
        SettingsStyle.fieldSurface.setFill(); path.fill(); (isRecording ? SettingsStyle.accent : SettingsStyle.fieldBorder.blended(withFraction: 0.15, of: SettingsStyle.primaryText) ?? SettingsStyle.fieldBorder).setStroke(); path.lineWidth = 1.5; path.stroke()
        let title = isRecording ? "Press shortcut…" : (shortcut.enabled && !shortcut.displayString.isEmpty ? shortcut.displayString : "Not set")
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: shortcut.enabled || isRecording ? SettingsStyle.primaryText : SettingsStyle.secondaryText]
        let size = (title as NSString).size(withAttributes: attrs); (title as NSString).draw(at: CGPoint(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2), withAttributes: attrs)
    }
    override func mouseDown(with event: NSEvent) { if !isRecording { startRecording() } }
    private func startRecording() {
        isRecording = true; onRecordingStateChanged?(true); needsDisplay = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown {
                if event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { self.stopRecording() }
                return event
            }
            if event.keyCode == 53 { self.stopRecording(); return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= ClipdeckCore.cmdKey }; if flags.contains(.shift) { modifiers |= ClipdeckCore.shiftKey }; if flags.contains(.option) { modifiers |= ClipdeckCore.optionKey }; if flags.contains(.control) { modifiers |= ClipdeckCore.controlKey }
            if (event.keyCode == 51 || event.keyCode == 117) && modifiers == 0 { self.onClear?() } else { self.onKeyRecorded?(UInt32(event.keyCode), modifiers) }
            self.stopRecording(); return nil
        }
    }
    func stopRecording() { guard isRecording else { return }; isRecording = false; if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }; needsDisplay = true; onRecordingStateChanged?(false) }
}
