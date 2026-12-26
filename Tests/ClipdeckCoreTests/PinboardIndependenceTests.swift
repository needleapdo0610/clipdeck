import Foundation
import SQLite3
import Testing
@testable import ClipdeckCore

@Suite struct PinboardIndependenceTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func textClip(_ text: String, imagePath: String? = nil) -> ClipItem {
        ClipItem(kind: imagePath == nil ? .text : .image, contentHash: DatabaseStore.sha256Hex(text), textContent: text, title: text, imagePath: imagePath)
    }

    @Test func deletingHistoryOriginalKeepsGroupCopyAndMedia() throws {
        let dir = try tempDir()
        let media = dir.appendingPathComponent("image.png")
        try Data([1, 2, 3]).write(to: media)
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(textClip("grouped image", imagePath: media.path))
        let group = try store.createPinboard(name: "Group")
        try store.assign(clipID: original.id, toPinboard: group.id)

        try store.deleteClip(id: original.id)
        #expect(try store.fetchClips(query: ClipQuery()).isEmpty)
        let kept = try store.fetchClips(query: ClipQuery(pinboardID: group.id))
        #expect(kept.count == 1)
        #expect(kept.first?.id != original.id)
        #expect(kept.first?.imagePath == media.path)
        #expect(FileManager.default.fileExists(atPath: media.path))
    }

    @Test func clearingAndPruningHistoryKeepsGroupItems() throws {
        let store = try DatabaseStore(path: ":memory:")
        let a = try store.insertOrBump(textClip("alpha"))
        let b = try store.insertOrBump(textClip("beta"))
        let group = try store.createPinboard(name: "Group")
        try store.assign(clipID: a.id, toPinboard: group.id)
        try store.assign(clipID: b.id, toPinboard: group.id)

        try store.pruneToLimit(0)
        #expect(try store.fetchClips(query: ClipQuery()).isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: group.id)).count == 2)

        _ = try store.insertOrBump(textClip("gamma"))
        try store.clearUnpinned()
        #expect(try store.fetchClips(query: ClipQuery()).isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: group.id)).count == 2)
        #expect(try store.totalClipCount() == 0)
    }

    @Test func deletingGroupCopyKeepsHistoryAndOtherGroups() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(textClip("shared"))
        let groupA = try store.createPinboard(name: "A")
        let groupB = try store.createPinboard(name: "B")
        try store.assign(clipID: original.id, toPinboard: groupA.id)
        try store.assign(clipID: original.id, toPinboard: groupB.id)
        let copyA = try #require(try store.fetchClips(query: ClipQuery(pinboardID: groupA.id)).first)
        let copyB = try #require(try store.fetchClips(query: ClipQuery(pinboardID: groupB.id)).first)
        #expect(copyA.id != copyB.id && copyA.id != original.id)

        try store.deleteClip(id: copyA.id)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: groupA.id)).isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: groupB.id)).map(\.id) == [copyB.id])
        #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == [original.id])

        // Removing through the pinboard API behaves the same way.
        try store.assign(clipID: original.id, toPinboard: groupA.id)
        let again = try #require(try store.fetchClips(query: ClipQuery(pinboardID: groupA.id)).first)
        try store.remove(clipID: again.id, fromPinboard: groupA.id)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: groupA.id)).isEmpty)
        #expect(try store.getClip(id: again.id) == nil)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: groupB.id)).count == 1)
        #expect(try store.fetchClips(query: ClipQuery()).count == 1)
    }

    @Test func addingSameItemToGroupTwiceDoesNotDuplicate() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(textClip("once"))
        let group = try store.createPinboard(name: "Group")
        try store.assign(clipID: original.id, toPinboard: group.id)
        try store.assign(clipID: original.id, toPinboard: group.id)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: group.id)).count == 1)
    }

    @Test func migrationSplitsLegacySharedPinboardLinks() throws {
        let dir = try tempDir()
        let path = dir.appendingPathComponent("legacy.sqlite").path
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        let legacy = """
        CREATE TABLE clips (rowid INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE,
            text_content TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL DEFAULT '', url_host TEXT, code_language TEXT, color_hex TEXT,
            image_path TEXT, thumbnail_path TEXT, file_paths_json TEXT NOT NULL DEFAULT '[]', ocr_text TEXT, source_app_name TEXT, source_bundle_id TEXT,
            byte_size INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL, use_count INTEGER NOT NULL DEFAULT 1);
        CREATE TABLE pinboards (id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, color_hex TEXT NOT NULL DEFAULT '#88C0D0', sort_order INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        CREATE TABLE pinboard_items (pinboard_id TEXT NOT NULL, clip_id TEXT NOT NULL, pinned_at REAL NOT NULL, PRIMARY KEY (pinboard_id, clip_id),
            FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE, FOREIGN KEY (clip_id) REFERENCES clips(id) ON DELETE CASCADE);
        INSERT INTO clips (id, kind, content_hash, text_content, title, image_path, created_at, updated_at) VALUES ('legacy-1', 'image', 'hash-1', 'legacy', 'legacy', '/tmp/legacy.png', 1, 1);
        INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at) VALUES ('legacy-2', 'text', 'hash-2', 'plain', 'plain', 2, 2);
        INSERT INTO pinboards (id, name, created_at) VALUES ('g1', 'One', 1), ('g2', 'Two', 2);
        INSERT INTO pinboard_items VALUES ('g1', 'legacy-1', 1), ('g2', 'legacy-1', 2);
        """
        #expect(sqlite3_exec(db, legacy, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        do {
            let store = try DatabaseStore(path: path)
            #expect(try store.fetchClips(query: ClipQuery()).count == 2)
            let one = try store.fetchClips(query: ClipQuery(pinboardID: "g1"))
            let two = try store.fetchClips(query: ClipQuery(pinboardID: "g2"))
            #expect(one.count == 1 && two.count == 1)
            #expect(one.first?.id != "legacy-1" && two.first?.id != "legacy-1" && one.first?.id != two.first?.id)
            #expect(one.first?.imagePath == "/tmp/legacy.png")
            try store.deleteClip(id: "legacy-1")
            #expect(try store.fetchClips(query: ClipQuery(pinboardID: "g1")).count == 1)
            #expect(try store.fetchClips(query: ClipQuery(pinboardID: "g2")).count == 1)
        }
        // Reopening does not split again.
        let reopened = try DatabaseStore(path: path)
        #expect(try reopened.fetchClips(query: ClipQuery(pinboardID: "g1")).count == 1)
        #expect(try reopened.fetchClips(query: ClipQuery(pinboardID: "g2")).count == 1)
        #expect(try reopened.fetchClips(query: ClipQuery()).map(\.id) == ["legacy-2"])
    }
}
