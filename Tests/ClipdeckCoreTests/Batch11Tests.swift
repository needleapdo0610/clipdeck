import Foundation
import Testing
@testable import ClipdeckCore

private struct StubWritingEngine: WritingEngine {
    let avail: WritingAvailability
    let delayMs: UInt64
    let result: String

    func availability() -> WritingAvailability { avail }

    func transform(_ text: String, action: WritingAction) async throws -> String {
        if delayMs > 0 {
            try await Task.sleep(nanoseconds: delayMs * 1_000_000)
        }
        try Task.checkCancellation()
        return result
    }
}

@Suite("Batch 11 — AI and MCP")
struct Batch11Tests {
    private func makeTempDB() throws -> (DatabaseStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-b11-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try DatabaseStore(path: dir.appendingPathComponent("clips.sqlite").path)
        return (store, dir)
    }

    private func send(_ server: MCPServer, method: String, params: [String: Any] = [:]) -> [String: Any] {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
        let data = try! JSONSerialization.data(withJSONObject: req)
        let respData = server.handleMessage(data)!
        return (try! JSONSerialization.jsonObject(with: respData)) as! [String: Any]
    }

    @Test("#47 MCP image access returns base64 image and rejects missing, oversized, excluded, and locked items")
    func mcpImageAccess() throws {
        let (store, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgURL = dir.appendingPathComponent("sample.png")
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        try pngBytes.write(to: imgURL)

        let bigURL = dir.appendingPathComponent("big.png")
        try Data(repeating: 0xAB, count: 4096).write(to: bigURL)

        let imgClip = try store.insertOrBump(ClipItem(kind: .image, contentHash: "h-img", textContent: "", title: "Sample", imagePath: imgURL.path, thumbnailPath: imgURL.path))
        let bigClip = try store.insertOrBump(ClipItem(kind: .image, contentHash: "h-big", textContent: "", title: "Big", imagePath: bigURL.path, thumbnailPath: bigURL.path))
        let excludedClip = try store.insertOrBump(ClipItem(kind: .image, contentHash: "h-excl", textContent: "", title: "Excluded", imagePath: imgURL.path, thumbnailPath: imgURL.path, sourceBundleID: "com.apple.Passwords"))
        let lockedClip = try store.insertOrBump(ClipItem(kind: .image, contentHash: "h-lock", textContent: "", title: "Secret", imagePath: imgURL.path, thumbnailPath: imgURL.path))
        let lockedBoard = try store.createPinboard(name: "Vault", colorHex: "#FF453A")
        try store.assign(clipID: lockedClip.id, toPinboard: lockedBoard.id)
        let lockedBoardItemID = try store.fetchClips(query: ClipQuery(pinboardID: lockedBoard.id)).first!.id
        try store.setPinboardLocked(id: lockedBoard.id, locked: true)

        let server = MCPServer(
            store: store,
            accessSettingsProvider: { MCPAccessSettings(enabled: true, allowLegacyUnauthenticated: true, maxImageBytes: 2048) },
            ignoredBundleIDsProvider: { ["com.apple.Passwords"] }
        )

        let ok = send(server, method: "tools/call", params: ["name": "get_clip_image", "arguments": ["clip_id": imgClip.id]])
        let okContent = ((ok["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(okContent?["type"] as? String == "image")
        #expect(okContent?["data"] as? String == pngBytes.base64EncodedString())
        #expect(okContent?["mimeType"] as? String == "image/png")

        let miss = send(server, method: "tools/call", params: ["name": "get_clip_image", "arguments": ["clip_id": "nonexistent"]])
        #expect((miss["result"] as? [String: Any])?["isError"] as? Bool == true)

        let over = send(server, method: "tools/call", params: ["name": "get_clip_image", "arguments": ["clip_id": bigClip.id]])
        #expect((over["result"] as? [String: Any])?["isError"] as? Bool == true)

        let excl = send(server, method: "tools/call", params: ["name": "get_clip_image", "arguments": ["clip_id": excludedClip.id]])
        #expect((excl["result"] as? [String: Any])?["isError"] as? Bool == true)

        let lockResp = send(server, method: "tools/call", params: ["name": "get_clip_image", "arguments": ["clip_id": lockedBoardItemID]])
        #expect((lockResp["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test("#48 MCP access control enforces enable switch, per-client tokens, write permissions, and immediate revocation")
    func mcpAccessControl() throws {
        let (store, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let creds = InMemoryMCPCredentialStore()
        var settings = MCPAccessSettings(enabled: true, allowLegacyUnauthenticated: false)
        let (roRec, roToken) = try MCPAccessManager.issueClient(name: "Reader", allowWrite: false, settings: &settings, store: creds)
        let (rwRec, rwToken) = try MCPAccessManager.issueClient(name: "Writer", allowWrite: true, settings: &settings, store: creds)

        let roServer = MCPServer(store: store, clientToken: roToken, credentialStore: creds, accessSettingsProvider: { settings })
        let rwServer = MCPServer(store: store, clientToken: rwToken, credentialStore: creds, accessSettingsProvider: { settings })
        let badServer = MCPServer(store: store, clientToken: "cdmcp_invalid", credentialStore: creds, accessSettingsProvider: { settings })

        let badList = send(badServer, method: "tools/list")
        #expect(badList["error"] != nil)

        let roWrite = send(roServer, method: "tools/call", params: ["name": "create_pinboard", "arguments": ["name": "Nope"]])
        #expect((roWrite["result"] as? [String: Any])?["isError"] as? Bool == true)

        let rwCreate = send(rwServer, method: "tools/call", params: ["name": "create_pinboard", "arguments": ["name": "From MCP"]])
        #expect((rwCreate["result"] as? [String: Any])?["isError"] == nil)
        let rwAdd = send(rwServer, method: "tools/call", params: ["name": "add_clip_to_pinboard", "arguments": ["pinboard_name": "From MCP", "text": "hello mcp"]])
        #expect((rwAdd["result"] as? [String: Any])?["isError"] == nil)
        #expect(try store.listPinboards().contains(where: { $0.name == "From MCP" }))

        MCPAccessManager.revokeClient(id: rwRec.id, settings: &settings, store: creds)
        let afterRevoke = send(rwServer, method: "tools/list")
        #expect(afterRevoke["error"] != nil)

        settings.enabled = false
        let afterDisable = send(roServer, method: "tools/list")
        #expect(afterDisable["error"] != nil)
        _ = roRec
    }

    @Test("#45 AI writing runner handles success, timeout, cancellation, and unavailable model")
    func aiWritingRunner() async throws {
        let okRunner = WritingRunner(engine: StubWritingEngine(avail: .available, delayMs: 5, result: "Polished text."), timeoutSeconds: 2)
        let output = try await okRunner.run("raw txt", action: .proofread)
        #expect(output == "Polished text.")

        let unavailRunner = WritingRunner(engine: StubWritingEngine(avail: .unavailable(reason: "No Apple Intelligence"), delayMs: 0, result: ""), timeoutSeconds: 2)
        await #expect(throws: WritingError.unavailable("No Apple Intelligence")) {
            _ = try await unavailRunner.run("raw", action: .rewrite)
        }

        let slowRunner = WritingRunner(engine: StubWritingEngine(avail: .available, delayMs: 400, result: "late"), timeoutSeconds: 0.06)
        await #expect(throws: WritingError.timedOut) {
            _ = try await slowRunner.run("raw", action: .concise)
        }

        let cancelTask = Task {
            let r = WritingRunner(engine: StubWritingEngine(avail: .available, delayMs: 500, result: "never"), timeoutSeconds: 5)
            return try await r.run("raw", action: .friendly)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            Issue.record("Expected cancellation")
        } catch let err as WritingError {
            #expect(err == .cancelled)
        } catch is CancellationError {
        }
    }

    @Test("#46 Context-aware suggestions rank locally and enforce ignored app, password field, and locked exclusions")
    func contextSuggestions() {
        let now = Date()
        let swiftClip = ClipItem(id: "c1", kind: .code, contentHash: "hc1", textContent: "NSGlassEffectView cornerRadius", title: "SwiftUI Glass", sourceAppName: "Xcode", sourceBundleID: "com.apple.dt.Xcode", updatedAt: now.addingTimeInterval(-600))
        let noteClip = ClipItem(id: "c2", kind: .text, contentHash: "hc2", textContent: "milk eggs bread", title: "Grocery", sourceAppName: "Notes", sourceBundleID: "com.apple.Notes", updatedAt: now.addingTimeInterval(-60))
        let lockedClip = ClipItem(id: "c3", kind: .text, contentHash: "hc3", textContent: "NSGlassEffectView token", title: "SwiftUI Secret", sourceBundleID: "com.apple.dt.Xcode", updatedAt: now)
        let ignoredClip = ClipItem(id: "c4", kind: .text, contentHash: "hc4", textContent: "NSGlassEffectView pass", title: "Password", sourceBundleID: "com.apple.Passwords", updatedAt: now)

        let ctx = ActiveWindowContext(appBundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: "DrawerPanelController.swift — NSGlassEffectView", isPasswordField: false)
        let res = ContextSuggestionRanker.rank(
            candidates: [noteClip, swiftClip, lockedClip, ignoredClip],
            context: ctx,
            ignoredBundleIDs: ["com.apple.Passwords"],
            lockedClipIDs: ["c3"],
            now: now
        )
        if case .suggestions(let items) = res {
            #expect(items.first?.id == "c1")
            #expect(!items.contains(where: { $0.id == "c3" || $0.id == "c4" }))
        } else {
            Issue.record("Expected suggestions")
        }

        let pwRes = ContextSuggestionRanker.rank(candidates: [swiftClip], context: ActiveWindowContext(appBundleID: "com.apple.Safari", isPasswordField: true), ignoredBundleIDs: [])
        if case .excluded = pwRes {} else { Issue.record("Expected password exclusion") }

        let igRes = ContextSuggestionRanker.rank(candidates: [swiftClip], context: ActiveWindowContext(appBundleID: "com.apple.Passwords"), ignoredBundleIDs: ["com.apple.Passwords"])
        if case .excluded = igRes {} else { Issue.record("Expected ignored app exclusion") }
    }
}
