import Translation
import AppKit
import ApplicationServices
import ClipdeckCore

/// Translates the selected text in the frontmost app and replaces it in place.

final class SelectionTranslator {
    private let monitor: ClipboardMonitor
    private let hud = TranslationHUD()
    private var busy = false

    init(monitor: ClipboardMonitor) { self.monitor = monitor }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func translateSelection() {
        guard !busy else { return }
        let anchor = NSEvent.mouseLocation
        guard AXIsProcessTrusted() else {
            hud.show("Clipdeck needs Accessibility access to translate the selection", spinning: false, near: anchor, autoHide: 3.5)
            return
        }
        guard let element = focusedElement() else {
            hud.show("No text selected", spinning: false, near: anchor, autoHide: 1.8)
            return
        }
        if isSecure(element) {
            hud.show("Translation is disabled in password fields", spinning: false, near: anchor, autoHide: 2.2)
            return
        }
        guard let selection = readSelection(element) else {
            hud.show("No text selected", spinning: false, near: anchor, autoHide: 1.8)
            return
        }
        busy = true
        let point = selectionBounds(element).map { NSPoint(x: $0.midX, y: $0.minY) } ?? anchor
        hud.show("Translating…", spinning: true, near: point)
        let settings = TranslationSettings.load()
        let started = Date()
        Task { @MainActor in
            defer { self.busy = false }
            await self.perform(selection, in: element, near: point, settings: settings, started: started)
        }
    }

    private func perform(_ selection: Selection, in element: AXUIElement, near point: NSPoint, settings: TranslationSettings, started: Date) async {
                do {
            let result = try await translate(selection, settings: settings)
            guard result.output.text != selection.text else {
                hud.show("Nothing to translate", spinning: false, near: point, autoHide: 1.6)
                return
            }
            guard replace(result, in: element, selection: selection) else {
                hud.show("Could not replace the selection", spinning: false, near: point, autoHide: 2.5)
                return
            }
            NSLog("Clipdeck translated selection in %.2fs", Date().timeIntervalSince(started))
            if let note = result.note {
                hud.show(note, spinning: false, near: point, autoHide: 2.5)
            } else {
                hud.hide()
            }
        } catch TranslationFailure.languagePackMissing(let source, let target) {
            let a = TranslationLanguage.named(source).name, b = TranslationLanguage.named(target).name
            hud.show("Download the \(a) ↔ \(b) language pack in System Settings › General › Language & Region › Translation Languages", spinning: false, near: point, autoHide: 6)
        } catch {
            hud.show("Translation failed", spinning: false, near: point, autoHide: 2.5)
        }
    }

    private struct Result {
        var output: TranslationOutput
        var rich: NSAttributedString?
        var note: String?
    }

    private func translate(_ selection: Selection, settings: TranslationSettings) async throws -> Result {
        var note: String?
        if settings.engine != .onDevice, case let key = TranslationKeychain.read(settings.engine) ?? "", !key.isEmpty || isLocal(settings.effectiveBaseURL) {
            let remote = RemoteTranslator(engine: settings.engine, baseURL: settings.effectiveBaseURL, model: settings.effectiveModel, apiKey: key ?? "")
            do {
                let output = try await withTimeout(TranslationProviderAPI.timeout + 1) {
                    try await TranslationPipeline.translate(selection.text, settings: settings, using: remote)
                }
                // Rich selections keep their styling through the on-device attributed pass below when possible.
                if selection.rich == nil { return Result(output: output, rich: nil, note: nil) }
                if let rich = try? await richTranslation(selection, output: output) { return Result(output: output, rich: rich, note: nil) }
                return Result(output: output, rich: nil, note: nil)
            } catch {
                note = "AI provider unavailable, used on-device translation"
            }
        } else if settings.engine != .onDevice {
            note = "No API key for \(settings.engine.title), used on-device translation"
        }
        let output = try await TranslationPipeline.translate(selection.text, settings: settings, using: OnDeviceTranslator())
        let rich = selection.rich == nil ? nil : try? await richTranslation(selection, output: output)
        return Result(output: output, rich: rich, note: note)
    }

    private func isLocal(_ base: String) -> Bool {
        guard let host = URL(string: base)?.host else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    private func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TranslationProviderError.badResponse("timeout")
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    // MARK: Rich text

    /// Translates each styled line body as attributed text and rebuilds the document with original prefixes.
    private func richTranslation(_ selection: Selection, output: TranslationOutput) async throws -> NSAttributedString? {
        guard #available(macOS 26.4, *), let rich = selection.rich, rich.string == selection.text else { return nil }
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: output.source), to: Locale.Language(identifier: output.target))
        guard status == .installed else { return nil }
        let keepLatin = output.source.hasPrefix("zh")
        let ns = rich.string as NSString
        var indices: [Int] = []
        var masks: [MaskedText] = []
        var inputs: [AttributedString] = []
        for (i, line) in output.lines.enumerated() where line.translatable && output.bodies[i] != line.body {
            let masked = TranslationLayout.mask(line.body, keepLatin: keepLatin)
            let range = NSRange(location: line.bodyOffset, length: line.body.utf16.count)
            guard NSMaxRange(range) <= ns.length else { return nil }
            let attributed = NSMutableAttributedString(attributedString: rich.attributedSubstring(from: range))
            applyPlaceholders(masked, to: attributed, body: line.body)
            indices.append(i)
            masks.append(masked)
            inputs.append(AttributedString(attributed))
        }
        guard !inputs.isEmpty else { return nil }
        let translated = try await OnDeviceTranslator().translate(inputs, from: output.source, to: output.target)
        var rebuilt: [Int: NSAttributedString] = [:]
        for (k, i) in indices.enumerated() {
            let piece = NSMutableAttributedString(attributedString: NSAttributedString(translated[k]))
            // Match the plain pipeline, which adds spaces after ASCII punctuation in English output.
            if output.target == "en", output.source != "en" {
                var search = 0
                while true {
                    let fixed = TranslationLayout.fixPunctuationSpacing(piece.string, source: output.source, target: output.target)
                    let current = piece.string as NSString
                    guard fixed != piece.string else { break }
                    let f = fixed as NSString
                    var cursor = search
                    while cursor < current.length && cursor < f.length && current.character(at: cursor) == f.character(at: cursor) { cursor += 1 }
                    guard cursor < f.length else { break }
                    let attrs = piece.attributes(at: max(0, cursor - 1), effectiveRange: nil)
                    piece.insert(NSAttributedString(string: f.substring(with: NSRange(location: cursor, length: 1)), attributes: attrs), at: cursor)
                    search = cursor + 1
                }
            }
            guard restoreTokens(masks[k], in: piece, original: rich, line: output.lines[i]) else { return nil }
            // The plain pipeline result is the reference; if the attributed pass changed placeholders, drop styling.
            guard piece.string == output.bodies[i] else { continue }
            rebuilt[i] = piece
        }
        guard !rebuilt.isEmpty else { return nil }
        let result = NSMutableAttributedString()
        for (i, line) in output.lines.enumerated() {
            let prefixRange = NSRange(location: line.bodyOffset - line.prefix.utf16.count, length: line.prefix.utf16.count)
            if prefixRange.length > 0 { result.append(rich.attributedSubstring(from: prefixRange)) }
            if let body = rebuilt[i] {
                result.append(body)
            } else if !output.bodies[i].isEmpty {
                let bodyRange = NSRange(location: line.bodyOffset, length: line.body.utf16.count)
                if output.bodies[i] == line.body, bodyRange.length > 0 {
                    result.append(rich.attributedSubstring(from: bodyRange))
                } else {
                    let attrs = bodyRange.length > 0 ? rich.attributes(at: bodyRange.location, effectiveRange: nil) : rich.attributes(at: max(0, min(line.bodyOffset, rich.length - 1)), effectiveRange: nil)
                    result.append(NSAttributedString(string: output.bodies[i], attributes: attrs))
                }
            }
            let suffixStart = line.bodyOffset + line.body.utf16.count
            let tail = line.suffix + line.ending
            if !tail.isEmpty {
                let r = NSRange(location: suffixStart, length: tail.utf16.count)
                if NSMaxRange(r) <= rich.length { result.append(rich.attributedSubstring(from: r)) } else { result.append(NSAttributedString(string: tail)) }
            }
        }
        return result
    }

    /// Replaces protected tokens in an attributed body with placeholders, matching the plain mask.
    private func applyPlaceholders(_ masked: MaskedText, to attributed: NSMutableAttributedString, body: String) {
        guard !masked.tokens.isEmpty else { return }
        // Walk the masked text; tokens appear in order.
        var searchStart = 0
        let ns = body as NSString
        for (i, token) in masked.tokens.enumerated() {
            let r = ns.range(of: token, range: NSRange(location: searchStart, length: ns.length - searchStart))
            guard r.location != NSNotFound else { return }
            searchStart = NSMaxRange(r)
            _ = i
        }
        // Replace from the end so earlier ranges stay valid.
        var found: [NSRange] = []
        searchStart = 0
        for token in masked.tokens {
            let r = ns.range(of: token, range: NSRange(location: searchStart, length: ns.length - searchStart))
            guard r.location != NSNotFound else { return }
            found.append(r)
            searchStart = NSMaxRange(r)
        }
        for (i, r) in found.enumerated().reversed() {
            let attrs = attributed.attributes(at: r.location, effectiveRange: nil)
            attributed.replaceCharacters(in: r, with: NSAttributedString(string: TranslationLayout.placeholder(i), attributes: attrs))
        }
    }

    private func restoreTokens(_ masked: MaskedText, in piece: NSMutableAttributedString, original: NSAttributedString, line: TranslationLine) -> Bool {
        for (i, token) in masked.tokens.enumerated() {
            let p = TranslationLayout.placeholder(i)
            let r = (piece.string as NSString).range(of: p)
            guard r.location != NSNotFound else { return false }
            // Reuse the token's original attributes.
            let bodyNS = line.body as NSString
            let tokenRange = bodyNS.range(of: token)
            var attrs = piece.attributes(at: r.location, effectiveRange: nil)
            if tokenRange.location != NSNotFound, line.bodyOffset + tokenRange.location < original.length {
                attrs = original.attributes(at: line.bodyOffset + tokenRange.location, effectiveRange: nil)
            }
            piece.replaceCharacters(in: r, with: NSAttributedString(string: token, attributes: attrs))
        }
        return true
    }

    // MARK: Reading the selection

    struct Selection {
        var text: String
        var rich: NSAttributedString?
        /// True when the text came from the pasteboard copy, which may carry RTF/HTML.
        var copied: Bool
    }

    private func focusedElement() -> AXUIElement? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    private func isSecure(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success, (subrole as? String) == (kAXSecureTextFieldSubrole as String) { return true }
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success, (role as? String) == "AXSecureTextField" { return true }
        return false
    }

    private func readSelection(_ element: AXUIElement) -> Selection? {
        var value: CFTypeRef?
        var axText: String?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success { axText = value as? String }

        // Copy once so rich formatting (RTF/HTML) is available; the pasteboard is restored and not recorded.
        if let copied = copySelection() {
            if let axText, !axText.isEmpty, copied.text != axText, copied.text.trimmingCharacters(in: .whitespacesAndNewlines) != axText.trimmingCharacters(in: .whitespacesAndNewlines) {
                return Selection(text: axText, rich: nil, copied: false)
            }
            return copied
        }
        guard let axText, !axText.isEmpty else { return nil }
        return Selection(text: axText, rich: nil, copied: false)
    }

    private func copySelection() -> Selection? {
        let board = NSPasteboard.general
        let snapshot = snapshotPasteboard()
        let count = board.changeCount
        postKey(8, flags: .maskCommand)
        let deadline = Date().addingTimeInterval(0.6)
        while board.changeCount == count && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        guard board.changeCount != count else { return nil }
        monitor.discardCurrentChange()
        let text = board.string(forType: .string)
        var rich: NSAttributedString?
        if let data = board.data(forType: .rtf) {
            rich = NSAttributedString(rtf: data, documentAttributes: nil)
        } else if let data = board.data(forType: .html) {
            rich = NSAttributedString(html: data, documentAttributes: nil)
        }
        restore(snapshot)
        guard let text, !text.isEmpty else { return nil }
        // HTML imports often add a trailing newline; compare normalized text.
        if let r = rich, r.string.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines) != text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines) { rich = nil }
        else if let r = rich, r.string != text {
            let trimmed = NSMutableAttributedString(attributedString: r)
            while trimmed.length > 0 && trimmed.string.hasSuffix("\n") { trimmed.deleteCharacters(in: NSRange(location: trimmed.length - 1, length: 1)) }
            rich = trimmed.string == text ? trimmed : nil
        }
        return Selection(text: text, rich: rich, copied: true)
    }

    private func selectionBounds(_ element: AXUIElement) -> NSRect? {
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success, let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &boundsValue) == .success, let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
        // Accessibility uses top-left screen coordinates.
        guard let primary = NSScreen.screens.first else { return nil }
        let y = primary.frame.maxY - rect.maxY
        return NSRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
    }

    // MARK: Replacing

    private func replace(_ result: Result, in element: AXUIElement, selection: Selection) -> Bool {
        // Make sure the selection is still the text we translated.
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success, let now = value as? String, !now.isEmpty, now != selection.text {
            return false
        }
        if result.rich == nil {
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue,
               AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, result.output.text as CFString) == .success {
                return true
            }
        }
        return paste(result)
    }

    private func paste(_ result: Result) -> Bool {
        let board = NSPasteboard.general
        let snapshot = snapshotPasteboard()
        let item = NSPasteboardItem()
        item.setString(result.output.text, forType: .string)
        if let rich = result.rich, let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]) {
            item.setData(rtf, forType: .rtf)
        }
        item.setData(Data(), forType: Self.transient)
        board.clearContents()
        board.writeObjects([item])
        monitor.discardCurrentChange()
        let written = board.changeCount
        postKey(9, flags: .maskCommand)
        // Give the target app time to read the pasteboard before restoring it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, board.changeCount == written else { return }
            self.restore(snapshot)
        }
        return true
    }

    private func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return }
        down.flags = flags; up.flags = flags
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboard() -> Snapshot {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }

    private func restore(_ snapshot: Snapshot) {
        let board = NSPasteboard.general
        board.clearContents()
        let items: [NSPasteboardItem] = snapshot.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            item.setData(Data(), forType: Self.transient)
            return item
        }
        if !items.isEmpty { board.writeObjects(items) }
        monitor.discardCurrentChange()
    }
}
