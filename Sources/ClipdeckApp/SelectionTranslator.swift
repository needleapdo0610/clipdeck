import Translation
import AppKit
import ApplicationServices
import ClipdeckCore

/// Translates the selected text in the frontmost app: replaces it in place when the target is editable,
/// otherwise shows the translation in a card next to the selection. Everything runs on the main actor,
/// and every failure ends in a visible message with the pasteboard restored.
@MainActor
final class SelectionTranslator {
    private let monitor: ClipboardMonitor
    private let hud = TranslationHUD()
    private var busy = false

    /// State kept while a card is open, so Replace and Swap can act on the same selection.
    private struct CardState {
        var element: AXUIElement
        var selection: Selection
        var result: Result
        var settings: TranslationSettings
        var bounds: NSRect?
        var mouse: NSPoint
        var canReplace: Bool
    }
    private var card: CardState?

    init(monitor: ClipboardMonitor) {
        self.monitor = monitor
        hud.onCopy = { [weak self] text in self?.copyToPasteboard(text) }
        hud.onReplace = { [weak self] in self?.replaceFromCard() }
        hud.onSwap = { [weak self] in self?.swapFromCard() }
        hud.onClose = { [weak self] in self?.card = nil }
    }

    /// Warms the on-device sessions for the configured language pair.
    func prewarm() {
        guard #available(macOS 26.0, *) else { return }
        OnDeviceSessions.shared.prewarm(settings: TranslationSettings.load())
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// forceCard is set when Option is held with the shortcut: always preview in the card.
    func translateSelection(forceCard: Bool = false) {
        let mouse = NSEvent.mouseLocation
        guard !busy else {
            // A second press while running is ignored; the running translation keeps its progress visible.
            if !hud.isVisible { hud.show("Still translating…", spinning: true, near: mouse, autoHide: 1.2) }
            return
        }
        // Show progress before any Accessibility or pasteboard work so the hotkey feels immediate.
        hud.show("Translating…", spinning: true, near: mouse)
        card = nil
        guard AXIsProcessTrusted() else {
            hud.show("Clipdeck needs Accessibility access to translate the selection", spinning: false, near: mouse, autoHide: 3.5)
            return
        }
        guard let element = focusedElement() else {
            hud.show("No text field is focused", spinning: false, near: mouse, autoHide: 1.8)
            return
        }
        if isSecure(element) {
            hud.show("Translation is disabled in password fields", spinning: false, near: mouse, autoHide: 2.2)
            return
        }
        guard let selection = readSelection(element), !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            hud.show("No text selected", spinning: false, near: mouse, autoHide: 1.8)
            return
        }
        busy = true
        let bounds = selectionBounds(element)
        let editability = TranslationEditability.decide(editFacts(element))
        if let bounds { hud.show("Translating…", spinning: true, near: mouse, selection: bounds) }
        let settings = TranslationSettings.load()
        let started = Date()
        Task { @MainActor in
            defer { self.busy = false }
            await self.perform(selection, in: element, bounds: bounds, mouse: mouse, settings: settings, started: started, editability: editability, forceCard: forceCard)
        }
    }

    private func perform(_ selection: Selection, in element: AXUIElement, bounds: NSRect?, mouse: NSPoint, settings: TranslationSettings, started: Date, editability: Editability, forceCard: Bool) async {
        do {
            let wantsCard = forceCard || editability != .editable
            let originalLines = TranslationLayout.split(selection.text)
            let streamDirection = TranslationDirection.resolve(text: selection.text, languageA: settings.languageA, languageB: settings.languageB)
            var firstLineAt: TimeInterval?
            // Streams partial results: the card fills line by line; in-place replacement stays atomic and shows a line count.
            let onProgress: @Sendable (TranslationProgress) -> Void = { [weak self] snapshot in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if firstLineAt == nil && snapshot.done > 0 {
                        firstLineAt = Date().timeIntervalSince(started)
                        NSLog("Clipdeck translation first line after %.2fs", firstLineAt ?? 0)
                    }
                    let count = "\(snapshot.done)/\(snapshot.total)"
                    if wantsCard {
                        let content = TranslationHUD.CardContent(original: selection.text, translated: snapshot.text, source: streamDirection.source, target: streamDirection.target,
                                                                 note: nil, canReplace: false, canSwap: false,
                                                                 translatedLines: snapshot.lines, translatedBodies: snapshot.bodies,
                                                                 originalLines: originalLines, pending: snapshot.pending, progress: count)
                        if self.hud.cardIsOpen { self.hud.updateStreamingCard(content) } else { self.hud.showCard(content, selection: bounds, mouse: mouse) }
                    } else {
                        self.hud.show("Translating… \(count)", spinning: true, near: mouse, selection: bounds)
                    }
                }
            }
            let result = try await translate(selection, settings: settings, progress: onProgress)
            guard result.output.text != selection.text else {
                hud.show("Nothing to translate", spinning: false, near: mouse, selection: bounds, autoHide: 1.6)
                return
            }
            if !wantsCard {
                switch await replace(result, in: element, selection: selection) {
                case .replaced:
                    NSLog("Clipdeck translated selection in %.2fs", Date().timeIntervalSince(started))
                    if let note = result.note {
                        hud.show(note, spinning: false, near: mouse, selection: bounds, autoHide: 2.5)
                    } else {
                        hud.hide()
                    }
                    return
                case .unchanged, .failed:
                    break
                }
            }
            // Not editable, unknown, preview requested, or the in-place write did not take: show the card.
            let canReplace = editability != .readOnly
            card = CardState(element: element, selection: selection, result: result, settings: settings, bounds: bounds, mouse: mouse, canReplace: canReplace)
            hud.showCard(cardContent(card!), selection: bounds, mouse: mouse)
            NSLog("Clipdeck translated selection to card in %.2fs", Date().timeIntervalSince(started))
        } catch TranslationFailure.languagePackMissing(let source, let target) {
            let a = TranslationLanguage.named(source).name, b = TranslationLanguage.named(target).name
            hud.show("Download the \(a) ↔ \(b) language pack in System Settings › General › Language & Region › Translation Languages", spinning: false, near: mouse, selection: bounds, autoHide: 6)
        } catch TranslationFailure.unavailable {
            hud.show("On-device translation needs macOS 26 or later", spinning: false, near: mouse, selection: bounds, autoHide: 3)
        } catch let TranslationFailure.message(text) {
            hud.show(text, spinning: false, near: mouse, selection: bounds, autoHide: 3)
        } catch {
            NSLog("Clipdeck translation failed: \(error.localizedDescription)")
            hud.show("Translation failed", spinning: false, near: mouse, selection: bounds, autoHide: 2.5)
        }
    }

    private func cardContent(_ state: CardState) -> TranslationHUD.CardContent {
        let lines = state.result.output.lines
        return TranslationHUD.CardContent(original: state.selection.text, translated: state.result.output.text,
                                   source: state.result.output.source, target: state.result.output.target,
                                   note: state.result.note, canReplace: state.canReplace, canSwap: true,
                                   translatedLines: lines, translatedBodies: state.result.output.bodies,
                                   originalLines: TranslationLayout.split(state.selection.text), pending: nil, progress: nil)
    }

    // MARK: Card actions

    private func copyToPasteboard(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    private func replaceFromCard() {
        guard let state = card, state.canReplace else { return }
        hud.hide()
        card = nil
        // Paste on the next turn, after the card has closed.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                switch await self.replace(state.result, in: state.element, selection: state.selection) {
                case .replaced: break
                case .unchanged, .failed:
                    self.copyToPasteboard(state.result.output.text)
                    self.hud.show("Could not replace the selection. The translation is on the clipboard.", spinning: false, near: state.mouse, selection: state.bounds, autoHide: 3)
                }
            }
        }
    }

    private func swapFromCard() {
        guard var state = card, !busy else { return }
        busy = true
        hud.setCardBusy(true)
        var settings = state.settings
        // Translate the original into the language it was translated from.
        settings.languageA = state.result.output.target
        settings.languageB = state.result.output.source
        let selection = state.selection
        Task { @MainActor in
            defer { self.busy = false; self.hud.setCardBusy(false) }
            do {
                let output = try await TranslationPipeline.translate(selection.text, settings: settings, using: OnDeviceTranslator(), direction: (source: settings.languageA, target: settings.languageB))
                guard self.card != nil, self.hud.isCard else { return }
                state.result = Result(output: output, rich: nil, note: nil)
                self.card = state
                self.hud.updateCard(self.cardContent(state))
            } catch {
                NSLog("Clipdeck swap translation failed: \(error.localizedDescription)")
            }
        }
    }

    private struct Result {
        var output: TranslationOutput
        var rich: NSAttributedString?
        var note: String?
    }

    private func translate(_ selection: Selection, settings: TranslationSettings, progress: (@Sendable (TranslationProgress) -> Void)? = nil) async throws -> Result {
        var note: String?
        if settings.engine != .onDevice, case let key = TranslationKeychain.read(settings.engine) ?? "", !key.isEmpty || isLocal(settings.effectiveBaseURL) {
            let remote = RemoteTranslator(engine: settings.engine, baseURL: settings.effectiveBaseURL, model: settings.effectiveModel, apiKey: key ?? "")
            do {
                let output = try await withTimeout(TranslationProviderAPI.timeout + 1) {
                    try await TranslationPipeline.translate(selection.text, settings: settings, using: remote)
                }
                let rich = await styledTranslation(selection, output: output)
                return Result(output: output, rich: rich, note: nil)
            } catch let TranslationProviderError.http(status) {
                note = TranslationOutcomeMessage.providerFallback(status: status)
            } catch {
                note = TranslationOutcomeMessage.providerFallback(status: nil)
            }
        } else if settings.engine != .onDevice {
            note = "No API key for \(settings.engine.title), used on-device translation"
        }
        let output = try await TranslationPipeline.translate(selection.text, settings: settings, using: OnDeviceTranslator(), progress: progress)
        let rich = await styledTranslation(selection, output: output)
        return Result(output: output, rich: rich, note: note)
    }

    /// Runs the attributed pass only when the rich text actually carries styling.
    private func styledTranslation(_ selection: Selection, output: TranslationOutput) async -> NSAttributedString? {
        guard let rich = selection.rich, Self.hasStyling(rich) else { return nil }
        return try? await richTranslation(selection, output: output)
    }

    /// True when any run differs in font traits, link, underline, strike or background, or fonts differ.
    static func hasStyling(_ rich: NSAttributedString) -> Bool {
        guard rich.length > 0 else { return false }
        var fonts = Set<String>()
        var styled = false
        rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) { attrs, _, stop in
            if attrs[.link] != nil || attrs[.backgroundColor] != nil { styled = true }
            if let u = attrs[.underlineStyle] as? Int, u != 0 { styled = true }
            if let s = attrs[.strikethroughStyle] as? Int, s != 0 { styled = true }
            if let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.bold) || traits.contains(.italic) { styled = true }
                fonts.insert(font.fontName + String(Double(font.pointSize)))
            }
            if styled { stop.pointee = true }
        }
        return styled || fonts.count > 1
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
            guard let first = try await group.next() else { throw TranslationProviderError.badResponse("timeout") }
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
        return unsafeBitCast(focused, to: AXUIElement.self)
    }

    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func isSecure(_ element: AXUIElement) -> Bool {
        if stringAttribute(element, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) { return true }
        return stringAttribute(element, kAXRoleAttribute) == "AXSecureTextField"
    }

    private func settable(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var flag = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &flag) == .success else { return nil }
        return flag.boolValue
    }

    private func editFacts(_ element: AXUIElement) -> AXEditFacts {
        var editable: Bool?
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &value) == .success, let n = value as? Bool { editable = n }
        return AXEditFacts(role: stringAttribute(element, kAXRoleAttribute),
                           subrole: stringAttribute(element, kAXSubroleAttribute),
                           selectedTextSettable: settable(element, kAXSelectedTextAttribute),
                           valueSettable: settable(element, kAXValueAttribute),
                           editableAttribute: editable)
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

    /// Waits briefly for the shortcut's modifiers to be released, so a held Shift does not turn ⌘C into ⌘⇧C.
    private func waitForModifierRelease() {
        _ = ModifierRelease.wait(timeout: 0.25, interval: 0.008,
                                 flags: { CGEventSource.flagsState(.combinedSessionState).rawValue },
                                 now: { ProcessInfo.processInfo.systemUptime },
                                 sleep: { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval($0)) })
    }

    private func copySelection() -> Selection? {
        let board = NSPasteboard.general
        let snapshot = snapshotPasteboard()
        waitForModifierRelease()
        let count = board.changeCount
        postKey(8, flags: .maskCommand)
        let deadline = Date().addingTimeInterval(0.6)
        // Poll the change count; the run loop keeps running so the app stays responsive.
        while board.changeCount == count && Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.004)) }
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
        guard AXValueGetValue(unsafeBitCast(boundsValue, to: AXValue.self), .cgRect, &rect), rect.height > 0 else { return nil }
        // Accessibility uses top-left screen coordinates.
        guard let primary = NSScreen.screens.first else { return nil }
        let y = primary.frame.maxY - rect.maxY
        return NSRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
    }

    // MARK: Replacing

    enum ReplaceOutcome { case replaced, unchanged, failed }

    private func currentSelection(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func replace(_ result: Result, in element: AXUIElement, selection: Selection) async -> ReplaceOutcome {
        if let now = currentSelection(element), !now.isEmpty, now != selection.text { return .failed }
        if result.rich == nil, settable(element, kAXSelectedTextAttribute) == true,
           AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, result.output.text as CFString) == .success {
            // Confirm the write took; some apps report success without changing anything.
            try? await Task.sleep(nanoseconds: 30_000_000)
            if let now = currentSelection(element), now == selection.text, !selection.text.isEmpty { return .unchanged }
            return .replaced
        }
        return await paste(result, in: element, selection: selection)
    }

    private func paste(_ result: Result, in element: AXUIElement, selection: Selection) async -> ReplaceOutcome {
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
        waitForModifierRelease()
        postKey(9, flags: .maskCommand)
        // Give the target app time to read the pasteboard, then check whether the selection changed.
        try? await Task.sleep(nanoseconds: 250_000_000)
        var outcome = ReplaceOutcome.replaced
        if let now = currentSelection(element), now == selection.text, result.output.text != selection.text {
            outcome = .unchanged
        }
        let restoreDelay = max(0, 0.6 - 0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) { [weak self] in
            guard let self, board.changeCount == written else { return }
            self.restore(snapshot)
        }
        return outcome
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

    // MARK: Debug entry point (no keystrokes): --translate-benchmark translates text and prints timings.

    final class FirstLineClock: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: TimeInterval = -1
        var value: TimeInterval { lock.lock(); defer { lock.unlock() }; return stored }
        func mark(_ t: TimeInterval) { lock.lock(); if stored < 0 { stored = t }; lock.unlock() }
    }

    static func runDebugBenchmark(text: String) async {
        let settings = TranslationSettings.load()
        if #available(macOS 26.0, *) { OnDeviceSessions.shared.prewarm(settings: settings) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        for run in 0..<3 {
            let t0 = Date()
            let first = FirstLineClock()
            do {
                let out = try await TranslationPipeline.translate(text, settings: settings, using: OnDeviceTranslator(), progress: { snapshot in
                    if snapshot.done > 0 { first.mark(Date().timeIntervalSince(t0)) }
                })
                print(String(format: "run %d first line %.0f ms total %.0f ms %@ -> %@", run, first.value * 1000, Date().timeIntervalSince(t0) * 1000, out.source, out.target))
                if run == 2 { print(out.text) }
            } catch {
                print("run \(run) failed: \(error)")
            }
        }
    }
}
