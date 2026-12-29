import AppKit
import Foundation
import Testing
@testable import ClipdeckCore

let standup = """
[Yesterday / 昨天完成事項] (12/24)
- NOTE-101 [Book Club] Reading list 整理、編號並完成紀錄
  - 編號 NOTE-102～NOTE-109，共 8 本
  - 新增 Recipes 分頁、Borrow／Return 名單、Export all、Overview 四張卡片
  - PR docs#1483、#1486 已 merge 並放到 staging
- Code review：docs#32

[Today / 今日預定事項] (12/28)
- NOTE-110：推進 PR docs#1478 的 review 與 merge
"""

@Suite struct TranslationLayoutTests {
    @Test func standupPrefixesAndBodies() {
        let lines = TranslationLayout.split(standup)
        #expect(lines.count == 9)
        #expect(lines[0].prefix == "")
        #expect(lines[0].body == "[Yesterday / 昨天完成事項] (12/24)")
        #expect(lines[1].prefix == "- ")
        #expect(lines[2].prefix == "  - ")
        #expect(lines[6].body == "")
        #expect(!lines[6].translatable)
        #expect(lines[8].prefix == "- ")
        #expect(lines.map(\.ending) == Array(repeating: "\n", count: 8) + [""])
        let ns = standup as NSString
        for line in lines where !line.body.isEmpty {
            #expect(ns.substring(with: NSRange(location: line.bodyOffset, length: line.body.utf16.count)) == line.body)
        }
    }

    @Test func identityRoundTrip() {
        for text in [standup, "a\r\nb\r\n", "tab\tindented\n\t- item  ", "emoji 👍🏽 and 🇹🇼\n", "", "\n\n", "no ending"] {
            let lines = TranslationLayout.split(text)
            #expect(TranslationLayout.assemble(lines, bodies: lines.map(\.body)) == text)
        }
    }

    @Test func crlfTabsAndTrailingSpaces() {
        let lines = TranslationLayout.split("\t1. First item  \r\n    * nested\t\r\n> quoted")
        #expect(lines[0].prefix == "\t1. ")
        #expect(lines[0].body == "First item")
        #expect(lines[0].suffix == "  ")
        #expect(lines[0].ending == "\r\n")
        #expect(lines[1].prefix == "    * ")
        #expect(lines[2].prefix == "> ")
        #expect(lines[2].ending == "")
    }

    @Test func markers() {
        let cases: [(String, String)] = [
            ("- [ ] todo", "- [ ] "), ("- [x] done", "- [x] "), ("(1) paren", "(1) "), ("2) two", "2) "),
            ("3、三", "3、"), ("a. letter", "a. "), ("## Heading", "## "), ("• bullet", "• "),
            ("-not a bullet", ""), ("1.5 release", ""), ("#hashtag", ""),
        ]
        for (line, prefix) in cases {
            #expect(TranslationLayout.split(line)[0].prefix == prefix, "\(line)")
        }
    }

    @Test func codeFencesAreUntouched() {
        let fence = "\u{60}\u{60}\u{60}"
        let text = "Intro\n\(fence)swift\nlet x = 1 // 註解\n\(fence)\n~~~\ncode\n~~~\nOutro"
        let lines = TranslationLayout.split(text)
        #expect(lines.map(\.translatable) == [true, false, false, false, false, false, false, true])
        #expect(TranslationLayout.assemble(lines, bodies: lines.map(\.body)) == text)
    }

    @Test func masksProtectedTokens() {
        let body = "PR docs#1483、#1486 已 merge，見 https://example.com/a?b=1 與 \u{60}config.json\u{60}，版本 1.4.2，日期 12/24，NOTE-102，路徑 src/app/main.ts"
        let masked = TranslationLayout.mask(body, keepLatin: false)
        for token in ["docs#1483", "#1486", "https://example.com/a?b=1", "\u{60}config.json\u{60}", "1.4.2", "12/24", "NOTE-102", "src/app/main.ts"] {
            #expect(masked.tokens.contains(token), "\(token) in \(masked.tokens)")
        }
        #expect(TranslationLayout.unmask(masked.text, tokens: masked.tokens) == body)
    }

    @Test func keepsLatinWordsOnlyWhenAsked() {
        let body = "其餘 5 本 Ready on Shelf，ReadingList_2026 改讀 Recipes"
        let kept = TranslationLayout.mask(body, keepLatin: true)
        #expect(kept.tokens.contains("Ready on Shelf"))
        #expect(kept.tokens.contains("Ready on Shelf"))
        #expect(kept.tokens.contains("ReadingList_2026"))
        #expect(kept.tokens.contains("Recipes"))
        let plain = TranslationLayout.mask("Push the review and merge", keepLatin: false)
        #expect(plain.tokens.isEmpty)
        let english = TranslationLayout.mask("Confirm the new values", keepLatin: true)
        #expect(!english.tokens.contains("Confirm"))
    }

    @Test func placeholderLossIsDetected() {
        let tokens = ["A-1", "B-2"]
        #expect(TranslationLayout.unmask("\(TranslationLayout.placeholder(0)) and \(TranslationLayout.placeholder(1))", tokens: tokens) == "A-1 and B-2")
        #expect(TranslationLayout.unmask("\(TranslationLayout.placeholder(0)) only", tokens: tokens) == nil)
        #expect(TranslationLayout.unmask("\(TranslationLayout.placeholder(0)) \(TranslationLayout.placeholder(0)) \(TranslationLayout.placeholder(1))", tokens: tokens) == nil)
    }

    @Test func pieceJoinKeepsTokenOrder() {
        let masked = TranslationLayout.mask("編號 NOTE-1～NOTE-2，共 8 本", keepLatin: false)
        let pieces = TranslationLayout.pieces(of: masked.text, tokenCount: masked.tokens.count)
        #expect(TranslationLayout.join(pieces: pieces, masked: masked.text, tokens: masked.tokens) == "編號 NOTE-1～NOTE-2，共 8 本")
        let reordered = TranslationLayout.join(pieces: ["Tickets ", " to ", ", 8 total"], masked: masked.text, tokens: masked.tokens)
        #expect(reordered == "Tickets NOTE-1 to NOTE-2, 8 total")
    }
}

@Suite struct TranslationDirectionTests {
    @Test func detectsChineseAndEnglish() {
        let zh = TranslationDirection.resolve(text: standup, languageA: "en", languageB: "zh-Hant")
        #expect(zh.source == "zh-Hant" && zh.target == "en")
        let en = TranslationDirection.resolve(text: "Please confirm the new values on staging and follow up on acceptance.", languageA: "en", languageB: "zh-Hant")
        #expect(en.source == "en" && en.target == "zh-Hant")
    }

    @Test func respectsSwappedPairOrder() {
        let zh = TranslationDirection.resolve(text: "確認新值並跟進驗收", languageA: "zh-Hant", languageB: "ja")
        #expect(zh.source == "zh-Hant" && zh.target == "ja")
    }

    @Test func identifiersOnlyFallBackToScript() {
        let ids = TranslationDirection.resolve(text: "NOTE-1 docs#2", languageA: "en", languageB: "zh-Hant")
        #expect(ids.target == "zh-Hant")
    }
}

final class FakeTranslator: SegmentTranslator, @unchecked Sendable {
    var calls: [[String]] = []
    let handler: ([String]) -> [String]
    init(_ handler: @escaping ([String]) -> [String]) { self.handler = handler }
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        calls.append(segments)
        return handler(segments)
    }
}

@Suite struct TranslationPipelineTests {
    @Test func preservesLayoutOfStandup() async throws {
        let fake = FakeTranslator { segments in segments.map { "T:" + $0 } }
        let out = try await TranslationPipeline.translate(standup, settings: TranslationSettings(), using: fake)
        // The fake leaves the Chinese in place, so the leftover repair retries twice and then keeps the text.
        #expect(fake.calls.count == 3)
        let before = standup.components(separatedBy: "\n")
        let after = out.text.components(separatedBy: "\n")
        #expect(before.count == after.count)
        for (b, a) in zip(before, after) {
            let bp = TranslationLayout.split(b)[0].prefix
            #expect(a.hasPrefix(bp))
            #expect(b.isEmpty == a.isEmpty)
        }
        for token in ["NOTE-101", "NOTE-102", "NOTE-109", "docs#1483", "#1486", "docs#32", "12/24", "12/28", "NOTE-110", "docs#1478"] {
            #expect(out.text.contains(token), "\(token)")
        }
        #expect(!out.text.contains(TranslationLayout.open))
    }

    @Test func lostPlaceholderFallsBackToPieces() async throws {
        let fake = FakeTranslator { segments in
            segments.map { $0.contains(TranslationLayout.open) ? "translated without tokens" : "piece" }
        }
        let text = "- 編號 NOTE-1～NOTE-2，共 8 本"
        let out = try await TranslationPipeline.translate(text, settings: TranslationSettings(), using: fake)
        #expect(out.text.hasPrefix("- "))
        #expect(out.text.contains("NOTE-1"))
        #expect(out.text.contains("NOTE-2"))
        #expect(!out.text.contains("translated without tokens"))
    }

    @Test func wrongCountFallsBackPerSegment() async throws {
        let fake = FakeTranslator { segments in segments.count > 1 ? ["only one"] : ["ok " + segments[0]] }
        let out = try await TranslationPipeline.translate("第一行\n第二行", settings: TranslationSettings(), using: fake)
        #expect(out.text == "ok 第一行\nok 第二行")
    }
}

@Suite struct TranslationProviderTests {
    @Test func buildsRequests() throws {
        let segments = ["你好", "世界"]
        let openAI = try TranslationProviderAPI.request(engine: .openAICompatible, baseURL: "https://api.example.com/v1/", model: "m", apiKey: "k", segments: segments, source: "zh-Hant", target: "en")
        #expect(openAI.url?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(openAI.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(openAI.timeoutInterval == 8)
        let body = try JSONSerialization.jsonObject(with: openAI.httpBody!) as! [String: Any]
        #expect(body["temperature"] as? Int == 0)
        let user = ((body["messages"] as! [[String: Any]])[1]["content"] as! String)
        #expect(try JSONDecoder().decode([String].self, from: Data(user.utf8)) == segments)

        let anthropic = try TranslationProviderAPI.request(engine: .anthropic, baseURL: "", model: "m", apiKey: "k", segments: segments, source: "en", target: "zh-Hant")
        #expect(anthropic.value(forHTTPHeaderField: "x-api-key") == "k")
        let gemini = try TranslationProviderAPI.request(engine: .gemini, baseURL: "", model: "gemini-x", apiKey: "k", segments: segments, source: "en", target: "ja")
        #expect(gemini.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-x:generateContent")
        #expect(gemini.url?.query == nil)
        #expect(gemini.value(forHTTPHeaderField: "x-goog-api-key") == "k")
    }

    @Test func parsesResponses() throws {
        let openAI = #"{"choices":[{"message":{"content":"[\"Hello\",\"World\"]"}}]}"#
        #expect(try TranslationProviderAPI.parse(engine: .openAICompatible, data: Data(openAI.utf8), expectedCount: 2) == ["Hello", "World"])
        let fenced = "{\"choices\":[{\"message\":{\"content\":\"\u{60}\u{60}\u{60}json\\n[\\\"Hi\\\"]\\n\u{60}\u{60}\u{60}\"}}]}"
        #expect(try TranslationProviderAPI.parse(engine: .openAICompatible, data: Data(fenced.utf8), expectedCount: 1) == ["Hi"])
        let anthropic = #"{"content":[{"type":"text","text":"[\"A\"]"}]}"#
        #expect(try TranslationProviderAPI.parse(engine: .anthropic, data: Data(anthropic.utf8), expectedCount: 1) == ["A"])
        let gemini = #"{"candidates":[{"content":{"parts":[{"text":"[\"B\",\"C\"]"}]}}]}"#
        #expect(try TranslationProviderAPI.parse(engine: .gemini, data: Data(gemini.utf8), expectedCount: 2) == ["B", "C"])
        #expect(throws: TranslationProviderError.countMismatch) {
            try TranslationProviderAPI.parse(engine: .gemini, data: Data(gemini.utf8), expectedCount: 3)
        }
        #expect(throws: (any Error).self) {
            try TranslationProviderAPI.parse(engine: .anthropic, data: Data(#"{"content":[{"text":"not json"}]}"#.utf8), expectedCount: 1)
        }
    }
}

@Suite struct TranslationShortcutTests {
    @Test func defaultAndConflicts() {
        let s = TranslationSettings()
        #expect(s.shortcut.keyCode == 37 && s.shortcut.modifiers == 768)
        #expect(!TranslationShortcut.conflicts(translation: s, screenshots: ScreenshotSettings()))
        if case .conflict = TranslationShortcut.validate(keyCode: 46, modifiers: 768, screenshots: ScreenshotSettings()) {} else { Issue.record("Code Shot conflict not detected") }
        if case .conflict = TranslationShortcut.validate(keyCode: 19, modifiers: 768, screenshots: ScreenshotSettings()) {} else { Issue.record("Region capture conflict not detected") }
        if case .conflict = TranslationShortcut.validate(keyCode: 9, modifiers: 768, screenshots: ScreenshotSettings()) {} else { Issue.record("Drawer conflict not detected") }
        if case .valid = TranslationShortcut.validate(keyCode: 37, modifiers: 768, screenshots: ScreenshotSettings()) {} else { Issue.record("Default rejected") }
    }

    @Test func settingsRoundTrip() {
        let suite = "io.clipdeck.translation.tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var s = TranslationSettings()
        s.engine = .anthropic
        s.languageB = "ja"
        s.save(to: defaults)
        #expect(TranslationSettings.load(from: defaults) == s)
        let encoded = String(decoding: defaults.data(forKey: TranslationSettings.defaultsKey)!, as: UTF8.self)
        #expect(!encoded.lowercased().contains("apikey"))
    }
}

@Suite struct TranslationPasteboardTests {
    @Test func restoreBringsBackOriginalContentsAndMarksTransient() {
        let board = NSPasteboard(name: NSPasteboard.Name("io.clipdeck.translation.pasteboard.test"))
        board.clearContents()
        board.setString("original", forType: .string)
        let snapshot = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let item = NSPasteboardItem()
        item.setString("translated", forType: .string)
        item.setData(Data(), forType: transient)
        board.clearContents()
        board.writeObjects([item])
        #expect(board.types?.contains(transient) == true)
        #expect(PrivacyFilter.shouldIgnore(pasteboardTypes: board.types!.map(\.rawValue), sourceBundleID: nil, ignoredBundleIDs: []))
        board.clearContents()
        let restored = snapshot.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            item.setData(Data(), forType: transient)
            return item
        }
        board.writeObjects(restored)
        #expect(board.string(forType: .string) == "original")
        #expect(board.types?.contains(transient) == true)
        board.releaseGlobally()
    }
}

/// Serves canned HTTP responses so provider calls can be tested without network access.
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
        }
        let (status, data) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct TranslationProviderNetworkTests {
    @Test func sendsBatchAndParsesReply() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        MockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            return (200, Data(#"{"choices":[{"message":{"content":"[\"Hello\",\"World\"]"}}]}"#.utf8))
        }
        let remote = RemoteTranslator(engine: .openAICompatible, baseURL: "https://mock.example/v1", model: "m", apiKey: "test-key", session: session)
        let out = try await remote.translate(["你好", "世界"], from: "zh-Hant", to: "en")
        #expect(out == ["Hello", "World"])

        MockURLProtocol.handler = { _ in (429, Data()) }
        await #expect(throws: TranslationProviderError.http(429)) {
            try await remote.translate(["你好"], from: "zh-Hant", to: "en")
        }
    }
}

// MARK: - Hardening and speed

private final class CountingTranslator: SegmentTranslator, @unchecked Sendable {
    var calls: [[String]] = []
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        calls.append(segments)
        return segments.map { "T:" + $0 }
    }
}

private final class FailingTranslator: SegmentTranslator {
    struct Boom: Error {}
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        throw Boom()
    }
}

@Suite struct TranslationHardeningTests {
    @Test func bilingualHeadingIsKept() {
        #expect(TranslationLayout.isBilingualHeading("[Yesterday / 昨天完成事項] (12/24)", source: "zh-Hant", target: "en"))
        #expect(TranslationLayout.isBilingualHeading("[Today / 今日預定事項] (12/28)", source: "en", target: "zh-Hant"))
        #expect(!TranslationLayout.isBilingualHeading("[Yesterday / Done yesterday]", source: "zh-Hant", target: "en"))
        #expect(!TranslationLayout.isBilingualHeading("- item / 項目", source: "zh-Hant", target: "en"))
        #expect(!TranslationLayout.isBilingualHeading("[Yesterday / 昨天完成事項]", source: "en", target: "fr"))
    }

    @Test func bilingualHeadingSurvivesPipeline() async throws {
        let t = CountingTranslator()
        let out = try await TranslationPipeline.translate(standup, settings: TranslationSettings(), using: t)
        #expect(out.text.contains("[Yesterday / 昨天完成事項] (12/24)"))
        #expect(out.text.contains("[Today / 今日預定事項] (12/28)"))
        #expect(!t.calls.flatMap { $0 }.contains { $0.contains("Yesterday") || $0.contains("Today") })
    }

    @Test func identicalSegmentsAreSentOnce() async throws {
        let t = CountingTranslator()
        let text = "- 重複的一行\n- 重複的一行\n- 另一行"
        let out = try await TranslationPipeline.translate(text, settings: TranslationSettings(), using: t)
        #expect(t.calls[0].count == 2)
        // Later calls are leftover repairs of the untranslated fake output; identical lines stay identical.
        #expect(t.calls.count == 3)
        let lines = out.text.components(separatedBy: "\n")
        #expect(lines[0] == lines[1])
        #expect(lines[0].hasPrefix("- T:"))
    }

    @Test func forcedDirectionOverridesDetection() async throws {
        let t = CountingTranslator()
        let out = try await TranslationPipeline.translate("這是一段中文", settings: TranslationSettings(), using: t, direction: (source: "en", target: "zh-Hant"))
        #expect(out.source == "en" && out.target == "zh-Hant")
    }

    @Test func chinesePartsStayWhenTranslatingIntoChinese() {
        let masked = TranslationLayout.mask("Deploy 完成 after review", keepLatin: false, keepHan: true)
        #expect(!masked.text.contains("完成"))
        #expect(masked.tokens.contains("完成"))
    }

    @Test func translatorFailurePropagates() async {
        await #expect(throws: FailingTranslator.Boom.self) {
            try await TranslationPipeline.translate("這是一段需要翻譯的中文", settings: TranslationSettings(), using: FailingTranslator())
        }
    }

    @Test func mismatchedAssemblyFallsBackToOriginal() {
        let lines = TranslationLayout.split("a\nb")
        #expect(TranslationLayout.assemble(lines, bodies: ["x"]) == "a\nb")
    }

    @Test func sessionCacheReusesPerPair() {
        final class Box { let id = UUID() }
        let cache = PairCache<Box>()
        let a = cache.value(source: "zh-Hant", target: "en") { Box() }
        let b = cache.value(source: "zh-Hant", target: "en") { Box() }
        let c = cache.value(source: "en", target: "zh-Hant") { Box() }
        #expect(a === b)
        #expect(a !== c)
        #expect(cache.creations == 2)
        cache.removeAll()
        #expect(cache.count == 0)
    }

    @Test func editabilityDecisions() {
        typealias F = AXEditFacts
        #expect(TranslationEditability.decide(F(role: "AXTextArea", selectedTextSettable: true)) == .editable)
        #expect(TranslationEditability.decide(F(role: "AXTextField", selectedTextSettable: false, valueSettable: true)) == .editable)
        #expect(TranslationEditability.decide(F(role: "AXTextField", selectedTextSettable: false, valueSettable: false)) == .readOnly)
        #expect(TranslationEditability.decide(F(role: "AXComboBox")) == .editable)
        #expect(TranslationEditability.decide(F(role: "AXWebArea", selectedTextSettable: false)) == .readOnly)
        #expect(TranslationEditability.decide(F(role: "AXStaticText")) == .readOnly)
        #expect(TranslationEditability.decide(F(role: "AXGroup", editableAttribute: true)) == .editable)
        #expect(TranslationEditability.decide(F(role: "AXGroup", editableAttribute: false)) == .readOnly)
        #expect(TranslationEditability.decide(F(role: "AXWebArea", selectedTextSettable: true)) == .editable)
        #expect(TranslationEditability.decide(nil) == .uncertain)
        #expect(TranslationEditability.decide(F(role: "AXGroup")) == .uncertain)
    }

    @Test func cardPlacementAvoidsSelectionAndStaysOnScreen() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let second = CGRect(x: 1440, y: 100, width: 1920, height: 1080)
        let size = CGSize(width: 420, height: 260)
        // Middle of the main screen: card goes below the selection.
        let sel = CGRect(x: 300, y: 500, width: 200, height: 20)
        let f = TranslationCardPlacement.frame(selection: sel, mouse: .zero, size: size, screen: main)
        #expect(f.maxY <= sel.minY)
        #expect(main.contains(f))
        // Near the bottom: card goes above.
        let low = CGRect(x: 300, y: 40, width: 200, height: 20)
        let g = TranslationCardPlacement.frame(selection: low, mouse: .zero, size: size, screen: main)
        #expect(g.minY >= low.maxY)
        #expect(main.contains(g))
        // Right edge: clamped inside.
        let edge = CGRect(x: 1400, y: 500, width: 30, height: 20)
        let h = TranslationCardPlacement.frame(selection: edge, mouse: .zero, size: size, screen: main)
        #expect(h.maxX <= main.maxX - TranslationCardPlacement.margin + 0.01)
        // Second display.
        let onSecond = CGRect(x: 3200, y: 600, width: 100, height: 18)
        #expect(TranslationCardPlacement.screen(for: onSecond, mouse: .zero, screens: [main, second]) == second)
        let s = TranslationCardPlacement.frame(selection: onSecond, mouse: .zero, size: size, screen: second)
        #expect(second.contains(s))
        #expect(!s.intersects(onSecond))
        // No selection: near the mouse, clamped.
        let m = TranslationCardPlacement.frame(selection: nil, mouse: CGPoint(x: 1435, y: 5), size: size, screen: main)
        #expect(main.contains(m))
        // Oversized card is shrunk to the screen.
        let big = TranslationCardPlacement.frame(selection: sel, mouse: .zero, size: CGSize(width: 3000, height: 3000), screen: main)
        #expect(main.contains(big))
        let limit = TranslationCardPlacement.maxSize(screen: main)
        #expect(limit.width == 520 && limit.height == 525)
    }

    @Test func modifierWaitStopsWhenReleasedOrTimesOut() {
        var clock = 0.0
        var polls = 0
        let released = ModifierRelease.wait(timeout: 0.25, interval: 0.01,
            flags: { polls += 1; return polls < 4 ? ModifierRelease.shift | ModifierRelease.command : 0 },
            now: { clock }, sleep: { clock += $0 })
        #expect(released)
        #expect(clock < 0.25)
        clock = 0
        let stuck = ModifierRelease.wait(timeout: 0.25, interval: 0.01,
            flags: { ModifierRelease.shift }, now: { clock }, sleep: { clock += $0 })
        #expect(!stuck)
        #expect(clock >= 0.25 && clock < 0.3)
        #expect(!ModifierRelease.anyHeld(0))
        #expect(ModifierRelease.anyHeld(ModifierRelease.option))
    }

    @Test func providerMessagesAreCalm() {
        #expect(TranslationOutcomeMessage.providerFallback(status: 401).contains("API key"))
        #expect(TranslationOutcomeMessage.providerFallback(status: 500).contains("500"))
        #expect(TranslationOutcomeMessage.providerFallback(status: nil).contains("unavailable"))
    }
}

@Suite struct TranslationCardRulesTests {
    @Test func dismissalOnlyByEscapeWhenKeyOrHoveredOrCloseButton() {
        typealias D = TranslationCardDismissal
        #expect(D.closes(on: .escape, cardIsKey: true, pointerOverCard: false))
        #expect(D.closes(on: .escape, cardIsKey: false, pointerOverCard: true))
        #expect(!D.closes(on: .escape, cardIsKey: false, pointerOverCard: false))
        #expect(D.closes(on: .closeButton, cardIsKey: false, pointerOverCard: false))
        #expect(!D.closes(on: .clickOutside, cardIsKey: true, pointerOverCard: false))
        #expect(!D.closes(on: .clickOutside, cardIsKey: false, pointerOverCard: false))
        #expect(!D.closes(on: .clickInside, cardIsKey: true, pointerOverCard: true))
    }

    @Test func draggedCardStaysReachableOnBothDisplays() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let second = CGRect(x: 1440, y: 100, width: 1920, height: 1080)
        let screens = [main, second]
        let inside = CGRect(x: 200, y: 200, width: 420, height: 300)
        #expect(TranslationCardPlacement.clamp(inside, screens: screens) == inside)
        let offRight = CGRect(x: 3300, y: 500, width: 420, height: 300)
        let a = TranslationCardPlacement.clamp(offRight, screens: screens)
        #expect(second.contains(a))
        let offLeft = CGRect(x: -800, y: -500, width: 420, height: 300)
        let b = TranslationCardPlacement.clamp(offLeft, screens: screens)
        #expect(main.contains(b))
        let above = CGRect(x: 1800, y: 2000, width: 420, height: 300)
        #expect(second.contains(TranslationCardPlacement.clamp(above, screens: screens)))
        let onSecond = CGRect(x: 2000, y: 300, width: 420, height: 300)
        #expect(TranslationCardPlacement.clamp(onSecond, screens: screens) == onSecond)
        // Partly off: pulled back onto its screen.
        let partial = CGRect(x: 1300, y: 800, width: 420, height: 300)
        let c = TranslationCardPlacement.clamp(partial, screens: screens)
        #expect(main.contains(c) || second.contains(c))
        #expect(TranslationCardPlacement.clamp(inside, screens: []) == inside)
    }

    @Test func providerCheckMessagesAreInlineAndCalm() {
        #expect(TranslationProviderCheck.message(for: TranslationProviderError.http(401)).contains("rejected"))
        #expect(TranslationProviderCheck.message(for: TranslationProviderError.http(404)).contains("404"))
        #expect(TranslationProviderCheck.message(for: TranslationProviderError.http(503)).contains("503"))
        #expect(TranslationProviderCheck.message(for: TranslationProviderError.badResponse("timeout")).contains("did not answer"))
        #expect(TranslationProviderCheck.message(for: TranslationProviderError.countMismatch).contains("unexpected"))
        #expect(TranslationProviderCheck.message(for: URLError(.notConnectedToInternet)).contains("network"))
        #expect(TranslationProviderCheck.message(for: URLError(.cannotFindHost)).contains("base URL"))
        struct Odd: Error {}
        #expect(!TranslationProviderCheck.message(for: Odd()).isEmpty)
    }
}

private final class ReverseProgressTranslator: SegmentTranslator, @unchecked Sendable {
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        segments.map { "T:" + $0 }
    }
    func translate(_ segments: [String], from source: String, to target: String, progress: SegmentProgress?) async throws -> [String] {
        let out = segments.map { "T:" + $0 }
        // Finish the last segment first, then the rest from the end.
        for i in out.indices.reversed() { progress?(i, out[i]) }
        return out
    }
}

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TranslationProgress] = []
    func add(_ s: TranslationProgress) { lock.lock(); items.append(s); lock.unlock() }
    var all: [TranslationProgress] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite struct TranslationStreamingTests {
    @Test func revealsLinesInDocumentOrder() async throws {
        let box = SnapshotBox()
        let text = "第一行內容\n第二行內容\n第三行內容"
        _ = try await TranslationPipeline.translate(text, settings: TranslationSettings(), using: ReverseProgressTranslator(), direction: ("zh-Hant", "en"), progress: { box.add($0) })
        let snaps = box.all
        #expect(snaps.count == 3)
        for snap in snaps {
            // Once a line is pending, every line after it is pending too.
            if let firstPending = snap.pending.firstIndex(of: true) {
                #expect(snap.pending[firstPending...].allSatisfy { $0 })
            }
            let revealed = snap.pending.filter { !$0 }.count
            #expect(snap.done <= revealed)
        }
        // The first callback is the last line finishing: nothing is revealed yet.
        #expect(snaps.first?.done == 0)
        #expect(snaps.last?.done == 3)
    }

    @Test func drawerCopyShortcutIsConsumedBeforeTheEditMenu() {
        // The drawer's local key monitor copies a text selection and swallows the event,
        // so the Edit menu's Copy item never sees it and cannot copy twice.
        #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: true, textViewFocused: true, selectionLength: 3) == .copySelection)
        #expect(TextShortcutRouter.action(keyCode: 8, commandOnly: true, textViewFocused: true, selectionLength: 0) == .existing)
    }
}

@Suite struct TranslationCardTypesettingTests {
    @Test func wrappedBulletsHangUnderTheirText() {
        let text = "- first item that wraps\n  - nested item that wraps\nplain"
        let lines = TranslationLayout.split(text)
        let style = TranslationCardTypesetting.Style(text: .white, muted: .gray, accent: .cyan, tag: .gray)
        let out = TranslationCardTypesetting.attributed(lines: lines, bodies: lines.map(\.body), style: style)
        var styles: [NSParagraphStyle] = []
        out.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: out.length)) { value, _, _ in
            if let p = value as? NSParagraphStyle { styles.append(p) }
        }
        #expect(styles.count == 3)
        guard styles.count == 3 else { return }
        #expect(styles[0].headIndent > styles[0].firstLineHeadIndent)
        #expect(styles[1].firstLineHeadIndent > styles[0].firstLineHeadIndent)
        #expect(styles[1].headIndent > styles[1].firstLineHeadIndent)
        #expect(out.string.hasPrefix("•\t"))
        #expect(styles[0].hyphenationFactor == 0)
    }
}

private final class ScriptedTranslator: SegmentTranslator, @unchecked Sendable {
    var calls: [[String]] = []
    let handler: ([String], Int) throws -> [String]
    init(_ handler: @escaping ([String], Int) throws -> [String]) { self.handler = handler }
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        calls.append(segments)
        return try handler(segments, calls.count)
    }
}

@Suite struct LeftoverRepairTests {
    @Test func slashJoinedChineseIsNotMaskedAsAPath() {
        let m = TranslationLayout.mask("已移回 Needs Action，並釐清 staging/preview/正式站的資料儲存方式", keepLatin: true)
        #expect(!m.tokens.contains { $0.contains("正式站") }, "\(m.tokens)")
        #expect(m.tokens.contains("staging/preview"))
        let path = TranslationLayout.mask("見 src/app/main.ts", keepLatin: true)
        #expect(path.tokens.contains("src/app/main.ts"))
    }

    @Test func leftoverChineseIsRetranslated() async throws {
        let t = ScriptedTranslator { segments, call in
            if call == 1 { return segments.map { $0.replacingOccurrences(of: "已移回 ", with: "Moved back to ").replacingOccurrences(of: "，並釐清 ", with: ", and clarified ") } }
            return segments.map { $0 == "正式站的資料儲存方式" ? "how the official site stores data" : $0 }
        }
        let out = try await TranslationPipeline.translate("已移回 Needs Action，並釐清 staging/preview/正式站的資料儲存方式", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text == "Moved back to Needs Action, and clarified staging/preview/how the official site stores data", "\(out.text)")
        #expect(t.calls.count == 2)
        #expect(t.calls[1] == ["正式站的資料儲存方式"])
    }

    @Test func leftoverEnglishIsRetranslatedWhenTargetIsChinese() async throws {
        let t = ScriptedTranslator { segments, call in
            if call == 1 { return segments.map { _ in "請在 Friday 之前 review the draft" } }
            return segments.map { $0 == "Friday" ? "星期五" : ($0 == "review the draft" ? "審閱草稿" : $0) }
        }
        let out = try await TranslationPipeline.translate("Please review the draft before Friday", settings: TranslationSettings(), using: t, direction: ("en", "zh-Hant"))
        #expect(!out.text.contains("Friday") && !out.text.contains("review"), "\(out.text)")
        #expect(t.calls.count == 2)
    }

    @Test func leftoverThatStaysUntranslatedIsKeptAfterTwoRetries() async throws {
        let t = ScriptedTranslator { segments, call in segments.map { _ in "Moved back, 正式站的資料儲存方式" } }
        let out = try await TranslationPipeline.translate("已移回，正式站的資料儲存方式", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text.contains("正式站的資料儲存方式"))
        #expect(t.calls.count == 3)
    }

    @Test func failingRetryKeepsCurrentTextAndDoesNotThrow() async throws {
        struct Boom: Error {}
        let t = ScriptedTranslator { segments, call in
            if call == 1 { return segments.map { _ in "Moved back, 正式站的資料儲存方式" } }
            throw Boom()
        }
        let out = try await TranslationPipeline.translate("已移回，正式站的資料儲存方式", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text.contains("Moved back, 正式站的資料儲存方式"), "\(out.text)")
        #expect(t.calls.count == 2)
    }

    @Test func fullyTranslatedOutputIsNotRetried() async throws {
        let t = ScriptedTranslator { segments, call in segments.map { _ in "Moved back to ⟦0⟧." } }
        let out = try await TranslationPipeline.translate("已移回 Needs Action", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text == "Moved back to Needs Action.", "\(out.text)")
        #expect(t.calls.count == 1, "\(t.calls)")
    }
}


@Suite struct MixedScriptAndConfidenceTests {
    @Test func zhToEnKeepsLowercaseLatinInlineForNaturalGrammar() async throws {
        var sent: [[String]] = []
        let t = FakeTranslator { segments in
            sent.append(segments)
            return segments.map { s in
                // Inline lowercase Latin word "bad" arrives without ⟦0⟧ placeholder.
                if s.contains("bad") { return "That would be too exhausting bad" }
                return s
            }
        }
        let out = try await TranslationPipeline.translate("這樣會太累 bad", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(sent.first?.first == "這樣會太累 bad")
        #expect(out.text == "That would be too exhausting bad")
    }

    @Test func droppedLatinWordTriggersStrictFallback() async throws {
        let t = FakeTranslator { segments in
            segments.map { s in
                // First pass drops "staging"; piece fallback translates Chinese piece around it.
                if s == "已部署到 staging 環境" { return "Deployed to test environment" }
                if s.contains("已部署到") { return "Deployed to" }
                if s.contains("環境") { return "environment" }
                return s
            }
        }
        let out = try await TranslationPipeline.translate("已部署到 staging 環境", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text.contains("staging"))
    }

    @Test func lowConfidenceGarbledOutputKeepsSource() async throws {
        let t = FakeTranslator { segments in
            segments.map { _ in "bad bad bad bad bad" }
        }
        let out = try await TranslationPipeline.translate("這句話很短", settings: TranslationSettings(), using: t, direction: ("zh-Hant", "en"))
        #expect(out.text == "這句話很短")
    }
}
