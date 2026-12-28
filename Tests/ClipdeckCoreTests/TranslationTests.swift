import AppKit
import Foundation
import Testing
@testable import ClipdeckCore

let standup = """
[Yesterday / 昨天完成事項] (12/24)
- NOTE-15609 [Area] Enhancement list 評估、開票並完成實作
  - 開票 NOTE-16974～NOTE-16981，共 8 張
  - 新增 Dashboard tab、Approve／Export 權限名單、Export all、Overview 四張卡片
  - PR docs#1483、#1486 已 merge 並部署到 staging
- Code review：docs#32

[Today / 今日預定事項] (12/28)
- NOTE-16461：推進 PR docs#1478 的 review 與 merge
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
        let body = "PR docs#1483、#1486 已 merge，見 https://example.com/a?b=1 與 \u{60}config.json\u{60}，版本 1.4.2，日期 12/24，NOTE-16974，路徑 src/app/main.ts"
        let masked = TranslationLayout.mask(body, keepLatin: false)
        for token in ["docs#1483", "#1486", "https://example.com/a?b=1", "\u{60}config.json\u{60}", "1.4.2", "12/24", "NOTE-16974", "src/app/main.ts"] {
            #expect(masked.tokens.contains(token), "\(token) in \(masked.tokens)")
        }
        #expect(TranslationLayout.unmask(masked.text, tokens: masked.tokens) == body)
    }

    @Test func keepsLatinWordsOnlyWhenAsked() {
        let body = "其餘 5 張 Ready on STG，PartnerTier_2026 改讀 Dashboard"
        let kept = TranslationLayout.mask(body, keepLatin: true)
        #expect(kept.tokens.contains("Ready on STG"))
        #expect(kept.tokens.contains("Ready on STG"))
        #expect(kept.tokens.contains("PartnerTier_2026"))
        #expect(kept.tokens.contains("Dashboard"))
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
        let masked = TranslationLayout.mask("開票 NOTE-1～NOTE-2，共 8 張", keepLatin: false)
        let pieces = TranslationLayout.pieces(of: masked.text, tokenCount: masked.tokens.count)
        #expect(TranslationLayout.join(pieces: pieces, masked: masked.text, tokens: masked.tokens) == "開票 NOTE-1～NOTE-2，共 8 張")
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
        #expect(fake.calls.count == 1)
        let before = standup.components(separatedBy: "\n")
        let after = out.text.components(separatedBy: "\n")
        #expect(before.count == after.count)
        for (b, a) in zip(before, after) {
            let bp = TranslationLayout.split(b)[0].prefix
            #expect(a.hasPrefix(bp))
            #expect(b.isEmpty == a.isEmpty)
        }
        for token in ["NOTE-15609", "NOTE-16974", "NOTE-16981", "docs#1483", "#1486", "docs#32", "12/24", "12/28", "NOTE-16461", "docs#1478"] {
            #expect(out.text.contains(token), "\(token)")
        }
        #expect(!out.text.contains(TranslationLayout.open))
    }

    @Test func lostPlaceholderFallsBackToPieces() async throws {
        let fake = FakeTranslator { segments in
            segments.map { $0.contains(TranslationLayout.open) ? "translated without tokens" : "piece" }
        }
        let text = "- 開票 NOTE-1～NOTE-2，共 8 張"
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
