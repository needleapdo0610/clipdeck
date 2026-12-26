import ClipdeckCore
import Foundation
import Testing

@Suite("ClipdeckCore")
struct ClipdeckCoreTests {

    @Test("Color parser handles hex, rgb, rgba, hsl")
    func colorParserFormats() {
        #expect(ColorParser.parse("#88C0D0")?.hexString == "#88C0D0")
        #expect(ColorParser.parse("#abc")?.hexString == "#AABBCC")
        #expect(ColorParser.parse("#88C0D080")?.hexString == "#88C0D080")
        #expect(ColorParser.parse("rgb(136, 192, 208)")?.hexString == "#88C0D0")
        #expect(ColorParser.parse("rgba(136, 192, 208, 0.5)")?.alpha == 0.5)
        let hsl = ColorParser.parse("hsl(193, 43%, 67%)")
        #expect(hsl != nil)
        #expect(ColorParser.parse("not a color") == nil)
    }

    @Test("Classifier distinguishes color, link, JSON, code, and plain text")
    func contentClassification() {
        let color = ContentClassifier.classify(text: "#88C0D0")
        #expect(color.kind == .color)
        #expect(color.colorHex == "#88C0D0")

        let link = ContentClassifier.classify(text: "https://www.github.com/needleapdo0610/clipdeck")
        #expect(link.kind == .link)
        #expect(link.urlHost == "github.com")

        let json = ContentClassifier.classify(text: "{\"service\":\"clipdeck\",\"fast\":true}")
        #expect(json.kind == .code)
        #expect(json.codeLanguage == "JSON")

        let swiftCode = ContentClassifier.classify(text: """
        import Foundation
        func greet(name: String) -> String {
            return "Hello, " + name
        }
        """)
        #expect(swiftCode.kind == .code)
        #expect(swiftCode.codeLanguage == "Swift")

        let sql = ContentClassifier.classify(text: "SELECT id, title FROM clips WHERE kind = 'code';")
        #expect(sql.kind == .code)
        #expect(sql.codeLanguage == "SQL")

        let prose = ContentClassifier.classify(text: "Remember to pick up coffee on the way home.")
        #expect(prose.kind == .text)
    }

    @Test("Code highlighter produces keyword, string, comment, number tokens")
    func syntaxHighlighting() {
        let tokens = CodeHighlighter.tokenize("let count = 42 // answer\nlet msg = \"ok\"")
        #expect(tokens.contains(where: { $0.kind == .keyword && $0.text == "let" }))
        #expect(tokens.contains(where: { $0.kind == .number && $0.text == "42" }))
        #expect(tokens.contains(where: { $0.kind == .comment }))
        #expect(tokens.contains(where: { $0.kind == .string && $0.text == "\"ok\"" }))
    }

    @Test("Privacy filter blocks concealed types and password managers")
    func privacyFiltering() {
        #expect(PrivacyFilter.shouldIgnore(
            pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            sourceBundleID: "com.apple.Safari"
        ) == true)

        #expect(PrivacyFilter.shouldIgnore(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.1password.1password"
        ) == true)

        #expect(PrivacyFilter.shouldIgnore(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Terminal"
        ) == false)
    }

    @Test("Secret masker redacts API keys and bearer tokens")
    func secretMasking() {
        let sample = "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"
        let masked = SecretMasker.maskPreview(sample)
        #expect(masked.wasMasked == true)
        #expect(masked.display.contains("••••••••"))
        #expect(!masked.display.contains("eyJhbGciOiJIUzI1Ni"))

        let safe = SecretMasker.maskPreview("Hello Nord Frost world")
        #expect(safe.wasMasked == false)
        #expect(safe.display == "Hello Nord Frost world")
    }

    @Test("All developer text transforms work accurately")
    func textTransforms() {
        let rawJSON = #"{"b":2,"a":1}"#
        let pretty = TextTransforms.apply(.jsonPrettyPrint, to: rawJSON)
        #expect(pretty != nil && pretty!.contains("\n"))
        #expect(TextTransforms.apply(.jsonMinify, to: pretty!) == #"{"a":1,"b":2}"#)

        let dirtyURL = "https://example.com/post?id=42&utm_source=twitter&fbclid=xyz&ref=home"
        #expect(TextTransforms.apply(.stripTrackingParams, to: dirtyURL) == "https://example.com/post?id=42")

        #expect(TextTransforms.apply(.urlEncode, to: "hello world") == "hello%20world")
        #expect(TextTransforms.apply(.urlDecode, to: "hello%20world") == "hello world")

        #expect(TextTransforms.apply(.stripFormatting, to: "  hello\u{00A0}world\r\n") == "hello world")
        #expect(TextTransforms.apply(.trimWhitespace, to: "  foo   bar  \n  baz\tqux ") == "foo bar\nbaz qux")

        #expect(TextTransforms.apply(.uppercase, to: "ClipDeck") == "CLIPDECK")
        #expect(TextTransforms.apply(.lowercase, to: "ClipDeck") == "clipdeck")
        #expect(TextTransforms.apply(.camelCase, to: "nord_frost_panel") == "nordFrostPanel")
        #expect(TextTransforms.apply(.snakeCase, to: "nordFrostPanel") == "nord_frost_panel")

        let encoded = TextTransforms.apply(.base64Encode, to: "clipdeck")
        #expect(encoded == "Y2xpcGRlY2s=")
        #expect(TextTransforms.apply(.base64Decode, to: encoded!) == "clipdeck")
        #expect(TextTransforms.apply(.base64Decode, to: "!!!not-base64!!!") == nil)
    }

    @Test("DatabaseStore handles insert, dedupe, FTS5 search, symbol search, OCR indexing, pinboards, and retention")
    func databaseOperations() throws {
        let store = try DatabaseStore(path: ":memory:")

        let c1 = ClipItem(
            kind: .code,
            contentHash: DatabaseStore.sha256Hex("let x = 1"),
            textContent: "let x = 1",
            title: "let x = 1",
            codeLanguage: "Swift",
            sourceAppName: "Xcode"
        )
        let c2 = ClipItem(
            kind: .color,
            contentHash: DatabaseStore.sha256Hex("#88C0D0"),
            textContent: "#88C0D0",
            title: "#88C0D0",
            subtitle: "rgb(136, 192, 208)",
            colorHex: "#88C0D0"
        )
        let c3 = ClipItem(
            kind: .image,
            contentHash: DatabaseStore.sha256Hex("img-1"),
            textContent: "Screenshot",
            title: "Screenshot 1200×800",
            subtitle: "1200×800"
        )

        let inserted1 = try store.insertOrBump(c1)
        _ = try store.insertOrBump(c2)
        let inserted3 = try store.insertOrBump(c3)
        #expect(try store.totalClipCount() == 3)

        let bumped = try store.insertOrBump(c1)
        #expect(bumped.id == inserted1.id)
        #expect(bumped.useCount == 2)
        #expect(try store.totalClipCount() == 3)

        try store.updateOCRText(clipID: inserted3.id, text: "Invoice total NT$ 4200")
        let ocrHits = try store.fetchClips(query: ClipQuery(searchText: "Invoice"))
        #expect(ocrHits.count == 1)
        #expect(ocrHits.first?.id == inserted3.id)

        let hexHits = try store.fetchClips(query: ClipQuery(searchText: "#88C0D0"))
        #expect(hexHits.count == 1)
        #expect(hexHits.first?.kind == .color)

        let board = try store.createPinboard(name: "Snippets", colorHex: "#D08770")
        try store.assign(clipID: inserted1.id, toPinboard: board.id)
        let boardItems = try store.fetchClips(query: ClipQuery(pinboardID: board.id))
        #expect(boardItems.count == 1)
        #expect(boardItems.first?.isPinned == true)

        try store.pruneToLimit(1)
        let remaining = try store.fetchClips(query: ClipQuery(limit: 10))
        // Pinboard items are independent copies, so pruning history may drop the original but never the pinboard copy.
        #expect(remaining.count == 1)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).count == 1)
    }

    @Test("MCPServer handles initialize, tools/list, search_clipboard, list_pinboards, and errors")
    func mcpProtocol() throws {
        let store = try DatabaseStore(path: ":memory:")
        let clip = try store.insertOrBump(ClipItem(
            kind: .link,
            contentHash: DatabaseStore.sha256Hex("https://swift.org"),
            textContent: "https://swift.org",
            title: "swift.org",
            urlHost: "swift.org"
        ))
        let board = try store.createPinboard(name: "Docs")
        try store.assign(clipID: clip.id, toPinboard: board.id)

        let server = MCPServer(store: store)

        func send(_ obj: [String: Any]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: obj)
            let resp = try #require(server.handleMessage(data))
            return try #require(JSONSerialization.jsonObject(with: resp) as? [String: Any])
        }

        let initResp = try send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])
        let initResult = try #require(initResp["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == "2024-11-05")

        let listResp = try send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = ((listResp["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        #expect(tools.count == 4)

        let searchResp = try send([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "search_clipboard", "arguments": ["query": "swift"]]
        ])
        let searchContent = (((searchResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(searchContent.contains("swift.org"))

        let boardResp = try send([
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "get_pinboard_items", "arguments": ["pinboard_name": "Docs"]]
        ])
        let boardContent = (((boardResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(boardContent.contains("swift.org"))

        let errResp = try send([
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "nonexistent_tool", "arguments": [:]]
        ])
        #expect(errResp["error"] != nil)
    }

    @Test("DrawerState clamps keyboard navigation bounds cleanly")
    func drawerStateNavigation() {
        var state = DrawerState()
        state.setItemsCount(5)
        state.open()
        #expect(state.isVisible == true)
        #expect(state.selectedIndex == 0)

        #expect(state.moveSelection(delta: -1) == 0)
        #expect(state.moveSelection(delta: 3) == 3)
        #expect(state.moveSelection(delta: 10) == 4)

        state.setItemsCount(2)
        #expect(state.selectedIndex == 1)

        state.setItemsCount(0)
        #expect(state.selectedIndex == 0)
        state.close()
        #expect(state.isVisible == false)
    }
}
