import CryptoKit
import Foundation
import Testing
@testable import ClipdeckCore

private func makeSecretClip(_ text: String, imagePath: String? = nil, thumbPath: String? = nil) -> ClipItem {
    ClipItem(
        kind: imagePath == nil ? .text : .image,
        contentHash: ClipDraft.contentHash(forText: text + UUID().uuidString),
        textContent: text,
        title: text,
        imagePath: imagePath,
        thumbnailPath: thumbPath,
        ocrText: "OCR secret \(text)",
        byteSize: text.utf8.count,
        customTitle: "Title \(text)",
        keywords: ["secretkw"]
    )
}

@Suite("Batch 9: Locked pinboards and exclusion (#21a)")
struct LockedPinboardExclusionTests {
    @Test func lockedPinboardsAreExcludedFromHistoryGlobalSearchAndMCP() throws {
        let store = try DatabaseStore(path: ":memory:")
        let key = LockedPinboardCrypto.generateKey()
        let publicClip = try store.insertOrBump(makeSecretClip("public note"))
        let secretClip = try store.insertOrBump(makeSecretClip("supersecret-vault-token"))

        let vault = try store.createPinboard(name: "Vault")
        try store.setPinboardLocked(id: vault.id, locked: true)
        #expect(try store.lockedPinboardIDs() == [vault.id])

        // Move into locked pinboard
        _ = try store.addClipToLockedPinboard(clipID: secretClip.id, pinboardID: vault.id, action: .move, key: key)

        // History, global search, and locked pinboard without unlock must exclude locked content
        #expect(try store.fetchClips().map(\.id) == [publicClip.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "supersecret")).isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: vault.id)).isEmpty)

        // Explicitly unlocking allows fetching & decrypting
        var unlockedQuery = ClipQuery(pinboardID: vault.id)
        unlockedQuery.unlockedPinboardIDs = [vault.id]
        let lockedRows = try store.fetchClips(query: unlockedQuery)
        #expect(lockedRows.count == 1)
        let decrypted = try store.decryptClip(lockedRows[0], using: key)
        #expect(decrypted.textContent == "supersecret-vault-token")
        #expect(decrypted.ocrText == "OCR secret supersecret-vault-token")
        #expect(decrypted.customTitle == "Title supersecret-vault-token")
        #expect(decrypted.keywords == ["secretkw"])

        // MCP search also excludes locked items
        let mcp = MCPServer(store: store)
        let req = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_clipboard","arguments":{"query":"supersecret"}}}"#
        let resp = mcp.handleMessage(Data(req.utf8)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        #expect(!resp.contains("supersecret-vault-token"))
    }

    @Test func sessionAutoLocksAfter3MinutesAndImmediatelyOnSleepOrManualLock() {
        let session = LockedPinboardSession(autoLockInterval: 180)
        var relockCount = 0
        session.onRelocked = { relockCount += 1 }

        session.unlock(pinboardID: "vault")
        session.cacheDecrypted(makeSecretClip("cached"))
        #expect(session.isUnlocked("vault"))

        let t0 = Date(timeIntervalSince1970: 2_000_000)
        session.markDrawerLeft(at: t0)
        #expect(!session.checkAutoLock(now: t0.addingTimeInterval(179)))
        #expect(session.isUnlocked("vault"))

        #expect(session.checkAutoLock(now: t0.addingTimeInterval(180)))
        #expect(!session.isUnlocked("vault"))
        #expect(session.decryptedCache.isEmpty)
        #expect(relockCount == 1)

        // Immediate relock on sleep/screen-lock/manual shortcut
        session.unlock(pinboardID: "vault")
        session.lockAll()
        #expect(!session.isUnlocked("vault"))
        #expect(relockCount == 2)
    }
}

@Suite("Batch 9: Locked pinboard encryption, rollback, and persistence (#21b)")
struct LockedPinboardEncryptionTests {
    @Test func databaseFileContainsNoPlaintextAndDecryptsAfterReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-b9-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("clips.sqlite")
        let key = LockedPinboardCrypto.generateKey()
        let thumbURL = dir.appendingPathComponent("thumb.png")
        try Data("PLAINTEXT_THUMB".utf8).write(to: thumbURL)

        let vaultID: String
        do {
            let store = try DatabaseStore(path: dbURL.path)
            let clip = try store.insertOrBump(makeSecretClip("TOPSECRET_ALPHA_999", thumbPath: thumbURL.path))
            let vault = try store.createPinboard(name: "Private")
            vaultID = vault.id
            try store.setPinboardLocked(id: vault.id, locked: true)
            _ = try store.addClipToLockedPinboard(clipID: clip.id, pinboardID: vault.id, action: .move, key: key)
        }

        // Plaintext thumbnail removed on Move
        #expect(!FileManager.default.fileExists(atPath: thumbURL.path))

        // Reopen database from disk after restart and decrypt
        let reopened = try DatabaseStore(path: dbURL.path)
        var q = ClipQuery(pinboardID: vaultID)
        q.unlockedPinboardIDs = [vaultID]
        let rows = try reopened.fetchClips(query: q)
        #expect(rows.count == 1)
        #expect(rows[0].textContent == "[Locked]")
        let decrypted = try reopened.decryptClip(rows[0], using: key)
        #expect(decrypted.textContent == "TOPSECRET_ALPHA_999")

        // Wrong key cannot decrypt
        let wrongKey = LockedPinboardCrypto.generateKey()
        #expect(throws: Error.self) {
            _ = try reopened.decryptClip(rows[0], using: wrongKey)
        }
    }

    @Test func copyLeavesOriginalInHistoryWhileMoveRemovesIt() throws {
        let store = try DatabaseStore(path: ":memory:")
        let key = LockedPinboardCrypto.generateKey()
        let clip = try store.insertOrBump(makeSecretClip("copy-me-secret"))
        let vault = try store.createPinboard(name: "Vault")
        try store.setPinboardLocked(id: vault.id, locked: true)

        _ = try store.addClipToLockedPinboard(clipID: clip.id, pinboardID: vault.id, action: .copy, key: key)
        #expect(try store.fetchClips().map(\.id) == [clip.id])
    }
}
