import AppKit
import ClipdeckCore
import QuartzCore
import UniformTypeIdentifiers

private final class CodeShotWindow: NSWindow {
    var shortcut: ((NSEvent) -> Bool)?
    var escape: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 && attachedSheet == nil { escape?(); return }
        super.sendEvent(event)
    }
}

private final class CodeShotCanvas: NSView {
    override func makeBackingLayer() -> CALayer {
        let gradient = CAGradientLayer()
        gradient.colors = [NSColor(calibratedWhite: 0.105, alpha: 1).cgColor, NSColor(calibratedRed: 0.078, green: 0.09, blue: 0.114, alpha: 1).cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 1); gradient.endPoint = CGPoint(x: 0.5, y: 0)
        return gradient
    }
    override var isFlipped: Bool { true }
}

private final class RoundedCodeShotPreview: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }
}

private final class CodeShotSwatch: NSButton {
    let color: NSColor
    let checker: Bool
    var selected = false { didSet { needsDisplay = true } }
    init(color: NSColor, checker: Bool = false, target: AnyObject, action: Selector) {
        self.color = color; self.checker = checker
        super.init(frame: .zero)
        self.target = target; self.action = action; isBordered = false; title = ""; focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        setButtonType(.momentaryChange)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 32) }
    override func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(x: 2, y: 4, width: 24, height: 24)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        NSGraphicsContext.saveGraphicsState(); path.addClip(); color.setFill(); rect.fill()
        if checker {
            NSColor.white.withAlphaComponent(0.38).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: 12, height: 12).fill()
            NSRect(x: rect.midX, y: rect.midY, width: 12, height: 12).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        (selected ? NSColor(calibratedRed: 0.298, green: 0.545, blue: 0.961, alpha: 1) : NSColor.white.withAlphaComponent(0.18)).setStroke()
        let outline = NSBezierPath(roundedRect: selected ? rect.insetBy(dx: -2, dy: -2) : rect, xRadius: 6, yRadius: 6)
        outline.lineWidth = selected ? 2 : 1; outline.stroke()
    }
}

final class CodeShotWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    private static var open: [CodeShotWindowController] = []
    private let code = NSTextView()
    private let preview = RoundedCodeShotPreview()
    private let editor = NSScrollView()
    private let language = NSPopUpButton()
    private let titleField = NSTextField(string: "")
    private let saveClip: (Data, String) -> Void
    private let editImage: (CGImage) -> Void
    private let fills = CanvasFillStyle.allCases.filter { $0 != .auto }
    private var themeIndex = 0, fillIndex = 0, paddingIndex = 2
    private var themeButtons: [CodeShotSwatch] = [], fillButtons: [CodeShotSwatch] = []
    private var paddingButtons: [EditorBarButton] = []
    private var numbersButton: EditorBarButton!, frameButton: EditorBarButton!, codeButton: EditorBarButton!
    private var numbersOn = false, frameOn = true, editing = false
    private var image: CGImage?
    private var renderWork: DispatchWorkItem?

    /// `sourceApp` is the app the text was selected in; it becomes the default frame title.
    static func show(initialText: String? = nil, sourceApp: String? = nil, saveClip: @escaping (Data, String) -> Void, editImage: @escaping (CGImage) -> Void) {
        let controller = CodeShotWindowController(initialText: initialText, sourceApp: sourceApp, saveClip: saveClip, editImage: editImage)
        open.append(controller); controller.showWindow(nil); NSApp.activate(ignoringOtherApps: true); controller.window?.makeKeyAndOrderFront(nil); controller.window?.makeFirstResponder(nil)
    }
    private init(initialText: String?, sourceApp: String?, saveClip: @escaping (Data, String) -> Void, editImage: @escaping (CGImage) -> Void) {
        self.saveClip = saveClip; self.editImage = editImage
        let window = CodeShotWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "New Code Shot"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua); window.contentMinSize = NSSize(width: 900, height: 560); window.center()
        window.setFrameAutosaveName("CodeShotWindow")
        super.init(window: window); window.delegate = self
        let preferences = CodeShotPreferences.load()
        themeIndex = CodeTheme.allCases.firstIndex(of: preferences.theme) ?? 0
        fillIndex = fills.firstIndex(of: preferences.backdrop) ?? fills.firstIndex(of: CodeShotPreferences.defaults.backdrop) ?? 0
        paddingIndex = CodePadding.allCases.firstIndex(of: preferences.padding) ?? 2
        numbersOn = preferences.lineNumbers; frameOn = preferences.windowFrame
        titleField.stringValue = sourceApp ?? ""
        window.shortcut = { [weak self] event in self?.handleShortcut(event) ?? false }
        window.escape = { [weak self] in guard let self else { return }; if self.editing { self.setEditing(false) } else { self.window?.close() } }
        buildUI(); code.string = initialText ?? NSPasteboard.general.string(forType: .string) ?? ""; refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    func windowWillClose(_ notification: Notification) { renderWork?.cancel(); Self.open.removeAll { $0 === self } }

    private func buildUI() {
        guard let window else { return }
        let root = CodeShotCanvas(); root.wantsLayer = true; window.contentView = root
        preview.wantsLayer = true; preview.layer?.cornerRadius = 14; preview.layer?.cornerCurve = .continuous; preview.layer?.masksToBounds = true
        preview.imageScaling = .scaleProportionallyUpOrDown; preview.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(preview)
        editor.scrollerStyle = .overlay; editor.drawsBackground = false; editor.hasVerticalScroller = true; editor.hasHorizontalScroller = true
        editor.borderType = .noBorder; editor.wantsLayer = true; editor.layer?.cornerRadius = 12; editor.layer?.cornerCurve = .continuous; editor.layer?.masksToBounds = true
        editor.layer?.borderWidth = 1; editor.layer?.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
        editor.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(editor); editor.isHidden = true
        code.isRichText = false; code.isAutomaticQuoteSubstitutionEnabled = false; code.isAutomaticDashSubstitutionEnabled = false
        code.isAutomaticTextReplacementEnabled = false; code.delegate = self; code.textContainerInset = NSSize(width: 28, height: 26)
        code.isHorizontallyResizable = true; code.isVerticallyResizable = true; code.autoresizingMask = [.width]
        code.textContainer?.widthTracksTextView = false; code.textContainer?.containerSize = NSSize(width: 100000, height: 1000000)
        editor.documentView = code

        let bar = NSVisualEffectView(); bar.material = .hudWindow; bar.blendingMode = .withinWindow; bar.state = .active
        bar.wantsLayer = true; bar.layer?.cornerRadius = 12; bar.layer?.cornerCurve = .continuous; bar.layer?.borderWidth = 1; bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
        bar.layer?.shadowColor = NSColor.black.cgColor; bar.layer?.shadowOpacity = 0.35; bar.layer?.shadowRadius = 18; bar.layer?.shadowOffset = CGSize(width: 0, height: -5)
        bar.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(bar)
        bar.setContentHuggingPriority(.required, for: .vertical); bar.setContentCompressionResistancePriority(.required, for: .vertical)
        func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
            let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = spacing
            return stack
        }
        func separator() -> NSView {
            let view = NSView(); view.wantsLayer = true; view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            view.widthAnchor.constraint(equalToConstant: 1).isActive = true; view.heightAnchor.constraint(equalToConstant: 20).isActive = true
            return view
        }
        func label(_ value: String) -> NSTextField {
            let field = NSTextField(labelWithString: value); field.font = .systemFont(ofSize: 12, weight: .medium); field.textColor = .secondaryLabelColor; return field
        }
        language.addItems(withTitles: CodeLanguage.allCases.map(\.title)); language.isBordered = false; language.font = .systemFont(ofSize: 12, weight: .medium)
        language.target = self; language.action = #selector(changed); language.widthAnchor.constraint(equalToConstant: 150).isActive = true
        for (index, theme) in CodeTheme.allCases.enumerated() {
            let button = CodeShotSwatch(color: NSColor(cgColor: theme.background) ?? .darkGray, target: self, action: #selector(selectTheme(_:)))
            button.tag = index; button.toolTip = theme.title; themeButtons.append(button)
        }
        let colors: [UInt] = [0xA89AC9, 0x497B9A, 0x535C6B, 0xCBB99B, 0x82B8A5, 0xD99179, 0x303D61, 0xAE7766, 0x8D9294, 0x607585, 0xDDD2BE, 0x555B68, 0x626773]
        for (index, fill) in fills.enumerated() {
            let hex = colors[index]
            let color = NSColor(calibratedRed: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: 1)
            let button = CodeShotSwatch(color: color, checker: fill == .transparent, target: self, action: #selector(selectFill(_:)))
            button.tag = index; button.toolTip = fill.title; fillButtons.append(button)
        }
        let first = row([language, separator(), label("Theme"), row(themeButtons, spacing: 2), separator(), label("Backdrop"), row(fillButtons, spacing: 2)])
        for (index, item) in CodePadding.allCases.enumerated() {
            let button = EditorBarButton(style: .toggle, title: item.title, target: self, action: #selector(selectPadding(_:)))
            button.tag = index; paddingButtons.append(button)
        }
        let paddingPill = row(paddingButtons, spacing: 1); paddingPill.wantsLayer = true; paddingPill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor; paddingPill.layer?.cornerRadius = 8
        numbersButton = EditorBarButton(style: .icon, symbol: "list.number", target: self, action: #selector(toggleNumbers)); numbersButton.toolTip = "Line numbers"
        frameButton = EditorBarButton(style: .icon, symbol: "macwindow", target: self, action: #selector(toggleFrame)); frameButton.toolTip = "Window frame"
        titleField.delegate = self; titleField.font = .systemFont(ofSize: 12); titleField.placeholderString = "Title"; titleField.isBordered = false; titleField.focusRingType = .none
        titleField.drawsBackground = true; titleField.wantsLayer = true; titleField.layer?.cornerRadius = 6; titleField.backgroundColor = NSColor.white.withAlphaComponent(0.06); titleField.textColor = .labelColor
        titleField.widthAnchor.constraint(equalToConstant: 120).isActive = true; titleField.heightAnchor.constraint(equalToConstant: 22).isActive = true
        codeButton = EditorBarButton(style: .toggle, symbol: "chevron.left.forwardslash.chevron.right", title: "Edit code", target: self, action: #selector(toggleEditing))
        let annotate = EditorBarButton(style: .labeled, symbol: "pencil.tip", title: "Annotate", target: self, action: #selector(edit)); annotate.toolTip = "Open the image in the annotation editor"
        let save = EditorBarButton(style: .labeled, title: "Save PNG", target: self, action: #selector(saveImage))
        let copy = EditorBarButton(style: .primary, title: "Copy ⌘C", target: self, action: #selector(copyImage)); copy.primaryColor = NSColor(srgbRed: 0.16, green: 0.36, blue: 0.78, alpha: 1)
        let second = row([label("Padding"), paddingPill, separator(), numbersButton, frameButton, separator(), titleField, separator(), codeButton, annotate, save, copy])
        let rows = NSStackView(views: [first, second]); rows.orientation = .vertical; rows.alignment = .centerX; rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14); rows.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(rows); rows.setHuggingPriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: bar.leadingAnchor), rows.trailingAnchor.constraint(equalTo: bar.trailingAnchor), rows.topAnchor.constraint(equalTo: bar.topAnchor), rows.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            bar.centerXAnchor.constraint(equalTo: root.centerXAnchor), bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24), bar.heightAnchor.constraint(equalToConstant: 100), bar.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 20), bar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            preview.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 40), preview.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -40), preview.topAnchor.constraint(equalTo: root.topAnchor, constant: 48), preview.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -32),
            editor.leadingAnchor.constraint(equalTo: preview.leadingAnchor), editor.trailingAnchor.constraint(equalTo: preview.trailingAnchor), editor.topAnchor.constraint(equalTo: preview.topAnchor), editor.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
        ])
        updateControls()
    }
    private func updateControls() {
        for (index, button) in themeButtons.enumerated() { button.selected = index == themeIndex }
        for (index, button) in fillButtons.enumerated() { button.selected = index == fillIndex }
        for (index, button) in paddingButtons.enumerated() { button.isActive = index == paddingIndex }
        numbersButton.isActive = numbersOn; frameButton.isActive = frameOn; codeButton.isActive = editing
        codeButton.title = editing ? "Done" : "Edit code"
    }
    @objc private func selectTheme(_ sender: NSButton) { themeIndex = sender.tag; settingsChanged() }
    @objc private func selectFill(_ sender: NSButton) { fillIndex = sender.tag; settingsChanged() }
    @objc private func selectPadding(_ sender: NSButton) { paddingIndex = sender.tag; settingsChanged() }
    @objc private func toggleNumbers() { numbersOn.toggle(); settingsChanged() }
    @objc private func toggleFrame() { frameOn.toggle(); settingsChanged() }
    private func settingsChanged() {
        CodeShotPreferences(theme: CodeTheme.allCases[themeIndex], backdrop: fills[fillIndex], padding: CodePadding.allCases[paddingIndex], lineNumbers: numbersOn, windowFrame: frameOn).save()
        updateControls(); scheduleRefresh()
    }
    @objc private func toggleEditing() { setEditing(!editing) }
    private func setEditing(_ value: Bool) {
        editing = value; preview.isHidden = value; editor.isHidden = !value; updateControls()
        if value { highlightCode(); window?.makeFirstResponder(code) } else { window?.makeFirstResponder(nil); refresh() }
    }
    func textDidChange(_ notification: Notification) { scheduleRefresh() }
    func controlTextDidChange(_ obj: Notification) { scheduleRefresh() }
    @objc private func changed() { scheduleRefresh() }
    private func scheduleRefresh() { renderWork?.cancel(); let work = DispatchWorkItem { [weak self] in self?.refresh() }; renderWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work) }
    private func highlightCode() {
        let theme = CodeTheme.allCases[themeIndex], selectedLanguage = CodeLanguage.allCases[max(0, language.indexOfSelectedItem)]
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        code.backgroundColor = NSColor(cgColor: theme.background) ?? .textBackgroundColor
        code.insertionPointColor = NSColor(cgColor: theme.token(.plain)) ?? .textColor
        guard let storage = code.textStorage else { return }
        let selection = code.selectedRange(); storage.beginEditing()
        var offset = 0
        for token in CodeTokenizer.tokenize(code.string, language: selectedLanguage) {
            let length = (token.text as NSString).length
            if length > 0 { storage.addAttributes([.font: font, .foregroundColor: NSColor(cgColor: theme.token(token.kind)) ?? NSColor.textColor], range: NSRange(location: offset, length: length)) }
            offset += length
        }
        storage.endEditing(); code.setSelectedRange(selection)
        code.typingAttributes = [.font: font, .foregroundColor: NSColor(cgColor: theme.token(.plain)) ?? NSColor.textColor]
    }
    private func refresh() {
        let selected = max(0, language.indexOfSelectedItem), detected = CodeLanguage.detect(code.string)
        language.item(at: 0)?.title = "Auto · \(detected.title)"
        let selectedLanguage = CodeLanguage.allCases[selected]
        var options = CodeShotOptions(); options.lineNumbers = numbersOn; options.windowFrame = frameOn; options.title = titleField.stringValue; options.backdrop = fills[fillIndex]; options.padding = CodePadding.allCases[paddingIndex]
        image = CodeShotRenderer.render(code: code.string, language: selectedLanguage, theme: CodeTheme.allCases[themeIndex], options: options)
        if editing { highlightCode() }
        if preview.image != nil { let transition = CATransition(); transition.type = .fade; transition.duration = 0.18; preview.wantsLayer = true; preview.layer?.add(transition, forKey: "previewFade") }
        if let image { preview.image = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width)/2, height: CGFloat(image.height)/2)) } else { preview.image = nil }
    }
    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        if event.keyCode == 8 {
            if window?.firstResponder === code && code.selectedRange().length > 0 { return false }
            copyImage(); return true
        }
        if event.keyCode == 1 { saveImage(); return true }
        return false
    }
    @objc private func copyImage() {
        refresh(); guard let image, let data = AnnotationRenderer.encodePNG(image) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setData(data, forType: .png); saveClip(data, "Code Shot"); FloatingToast.show("Copied"); window?.close()
    }
    @objc private func saveImage() {
        refresh(); guard let image, let data = AnnotationRenderer.encodePNG(image), let window else { return }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Code Shot \(formatter.string(from: Date())).png"; panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window) { response in if response == .OK, let url = panel.url { do { try data.write(to: url); FloatingToast.show("Saved \(url.lastPathComponent)") } catch { FloatingToast.show("Could not save image") } } }
    }
    @objc private func edit() { refresh(); guard let image else { return }; window?.close(); editImage(image) }
}
