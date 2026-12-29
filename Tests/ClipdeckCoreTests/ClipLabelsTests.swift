import Foundation
import SQLite3
import Testing
@testable import ClipdeckCore

@Suite struct ClipLabelsTests {
    private func tempDatabasePath() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("labels.sqlite").path
    }

    private func clip(_ text: String, updatedAt: TimeInterval) -> ClipItem {
        let date = Date(timeIntervalSince1970: updatedAt)
        return ClipItem(kind: .text, contentHash: DatabaseStore.sha256Hex(text), textContent: text, title: text, createdAt: date, updatedAt: date)
    }

    private func columnNames(_ path: String) -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(clips);", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var names: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            names.append(String(cString: sqlite3_column_text(stmt, 1)))
        }
        return names
    }

    // MARK: - Migration

    /// A database with the schema and data written before titles and keywords existed.
    private func writeOldSchemaDatabase() throws -> String {
        let path = try tempDatabasePath()
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        let oldSchema = """
        CREATE TABLE clips (rowid INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE,
            text_content TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL DEFAULT '', url_host TEXT, code_language TEXT, color_hex TEXT,
            image_path TEXT, thumbnail_path TEXT, file_paths_json TEXT NOT NULL DEFAULT '[]', ocr_text TEXT, source_app_name TEXT, source_bundle_id TEXT,
            byte_size INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL, use_count INTEGER NOT NULL DEFAULT 1,
            in_history INTEGER NOT NULL DEFAULT 1);
        CREATE VIRTUAL TABLE clips_fts USING fts5(text_content, title, subtitle, url_host, source_app_name, ocr_text,
            content='clips', content_rowid='rowid', tokenize='unicode61');
        CREATE TRIGGER clips_ai AFTER INSERT ON clips BEGIN
            INSERT INTO clips_fts(rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES (new.rowid, new.text_content, new.title, new.subtitle, coalesce(new.url_host, ''), coalesce(new.source_app_name, ''), coalesce(new.ocr_text, ''));
        END;
        CREATE TRIGGER clips_ad AFTER DELETE ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES ('delete', old.rowid, old.text_content, old.title, old.subtitle, coalesce(old.url_host, ''), coalesce(old.source_app_name, ''), coalesce(old.ocr_text, ''));
        END;
        CREATE TRIGGER clips_au AFTER UPDATE ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES ('delete', old.rowid, old.text_content, old.title, old.subtitle, coalesce(old.url_host, ''), coalesce(old.source_app_name, ''), coalesce(old.ocr_text, ''));
            INSERT INTO clips_fts(rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES (new.rowid, new.text_content, new.title, new.subtitle, coalesce(new.url_host, ''), coalesce(new.source_app_name, ''), coalesce(new.ocr_text, ''));
        END;
        CREATE TABLE pinboards (id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, color_hex TEXT NOT NULL DEFAULT '#88C0D0', sort_order INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE pinboard_items (pinboard_id TEXT NOT NULL, clip_id TEXT NOT NULL, pinned_at REAL NOT NULL, PRIMARY KEY (pinboard_id, clip_id),
            FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE, FOREIGN KEY (clip_id) REFERENCES clips(id) ON DELETE CASCADE);
        INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, use_count, in_history)
            VALUES ('history-1', 'text', 'hash-1', 'sample history text', 'sample history text', 10, 20, 3, 1);
        INSERT INTO clips (id, kind, content_hash, text_content, title, url_host, created_at, updated_at, in_history)
            VALUES ('board-1', 'link', 'hash-2', 'https://example.com/page', 'example.com', 'example.com', 11, 21, 0);
        INSERT INTO pinboards (id, name, created_at) VALUES ('board', 'Links', 1);
        INSERT INTO pinboard_items VALUES ('board', 'board-1', 5);
        """
        #expect(sqlite3_exec(db, oldSchema, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        return path
    }

    @Test func migrationAddsLabelColumnsAndKeepsExistingData() throws {
        let path = try writeOldSchemaDatabase()
        do {
            let store = try DatabaseStore(path: path)
            let columns = columnNames(path)
            #expect(columns.contains("custom_title"))
            #expect(columns.contains("keywords_json"))

            let history = try #require(try store.getClip(id: "history-1"))
            #expect(history.textContent == "sample history text")
            #expect(history.useCount == 3)
            #expect(history.updatedAt == Date(timeIntervalSince1970: 20))
            #expect(history.customTitle == nil)
            #expect(history.keywords.isEmpty)

            let board = try store.fetchClips(query: ClipQuery(pinboardID: "board"))
            #expect(board.map(\.id) == ["board-1"])
            #expect(board.first?.urlHost == "example.com")
            #expect(board.first?.customTitle == nil && board.first?.keywords == [])
            #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == ["history-1"])

            try store.setLabels(clipID: "board-1", customTitle: "Docs link", keywords: ["reference"])
            #expect(try store.fetchClips(query: ClipQuery(searchText: "reference", pinboardID: "board")).map(\.id) == ["board-1"])
            #expect(try store.fetchClips(query: ClipQuery(searchText: "sample")).map(\.id) == ["history-1"])
        }

        // Reopening runs migrate again without error and keeps the labels.
        let reopened = try DatabaseStore(path: path)
        let board = try #require(try reopened.getClip(id: "board-1"))
        #expect(board.customTitle == "Docs link")
        #expect(board.keywords == ["reference"])
        #expect(columnNames(path).filter { $0 == "custom_title" || $0 == "keywords_json" }.count == 2)
    }

    @Test func readOnlyOpenOfUnmigratedDatabaseStillReadsClips() throws {
        // clipdeck-mcp opens read-only and cannot migrate, so it must still work before the app has.
        let path = try writeOldSchemaDatabase()
        let store = try DatabaseStore(path: path, readOnly: true)
        #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == ["history-1"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "sample")).map(\.id) == ["history-1"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "page", pinboardID: "board")).map(\.id) == ["board-1"])
        #expect(try store.getClip(id: "board-1")?.keywords == [])
        #expect(!columnNames(path).contains("custom_title"))
    }

    // MARK: - Saving labels

    @Test func savingAndClearingLabelsKeepsHistoryOrder() throws {
        let store = try DatabaseStore(path: try tempDatabasePath())
        let older = try store.insertOrBump(clip("older clip", updatedAt: 100))
        let newer = try store.insertOrBump(clip("newer clip", updatedAt: 200))

        try store.setLabels(clipID: older.id, customTitle: "  Reaction image  ", keywords: ["fun", " Fun ", "", "meme"])
        let saved = try #require(try store.getClip(id: older.id))
        #expect(saved.customTitle == "Reaction image")
        #expect(saved.keywords == ["fun", "meme"])
        #expect(saved.updatedAt == Date(timeIntervalSince1970: 100))
        #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == [newer.id, older.id])

        try store.setLabels(clipID: older.id, customTitle: "   ", keywords: [])
        let cleared = try #require(try store.getClip(id: older.id))
        #expect(cleared.customTitle == nil)
        #expect(cleared.keywords.isEmpty)
        #expect(cleared.updatedAt == Date(timeIntervalSince1970: 100))
    }

    @Test func keywordsWithSlashesAndCJKRoundTrip() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(clip("path note", updatedAt: 1))
        try store.setLabels(clipID: item.id, customTitle: nil, keywords: ["a/b", "設計稿"])
        #expect(try store.getClip(id: item.id)?.keywords == ["a/b", "設計稿"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "a/b")).map(\.id) == [item.id])
    }

    @Test func pinboardCopyKeepsLabelsAndStaysIndependent() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(clip("shared snippet", updatedAt: 1))
        try store.setLabels(clipID: original.id, customTitle: "Snippet", keywords: ["shell"])
        let board = try store.createPinboard(name: "Saved")
        try store.assign(clipID: original.id, toPinboard: board.id)

        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        #expect(copy.id != original.id)
        #expect(copy.customTitle == "Snippet")
        #expect(copy.keywords == ["shell"])

        try store.setLabels(clipID: copy.id, customTitle: "Renamed copy", keywords: [])
        #expect(try store.getClip(id: original.id)?.customTitle == "Snippet")
        #expect(try store.getClip(id: original.id)?.keywords == ["shell"])
    }

    // MARK: - Search

    @Test func titleAndKeywordMatchesRankAboveContentMatches() throws {
        let store = try DatabaseStore(path: ":memory:")
        let labeled = try store.insertOrBump(clip("https://example.com/changes", updatedAt: 100))
        let contentOnly = try store.insertOrBump(clip("release notes draft", updatedAt: 300))
        let cjkContent = try store.insertOrBump(clip("部署腳本", updatedAt: 300))
        let unrelated = try store.insertOrBump(clip("unrelated", updatedAt: 400))
        try store.setLabels(clipID: labeled.id, customTitle: "Release Notes", keywords: ["Weekly", "部署流程"])

        #expect(try store.fetchClips(query: ClipQuery(searchText: "release")).map(\.id) == [labeled.id, contentOnly.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "RELEASE")).map(\.id) == [labeled.id, contentOnly.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "weekly")).map(\.id) == [labeled.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "部署")).map(\.id) == [labeled.id, cjkContent.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "流程")).map(\.id) == [labeled.id])
        // The limit applies after label matches are merged in.
        #expect(try store.fetchClips(query: ClipQuery(searchText: "release", limit: 1)).map(\.id) == [labeled.id])
        #expect(!(try store.fetchClips(query: ClipQuery(searchText: "release")).map(\.id).contains(unrelated.id)))
    }

    @Test func jsonPunctuationInStoredKeywordsIsNotAMatch() throws {
        let store = try DatabaseStore(path: ":memory:")
        let labeled = try store.insertOrBump(clip("plain words", updatedAt: 1))
        _ = try store.insertOrBump(clip("more words", updatedAt: 2))
        try store.setLabels(clipID: labeled.id, customTitle: nil, keywords: ["fun", "meme"])
        for query in ["[", "]", "\"", ","] {
            #expect(try store.fetchClips(query: ClipQuery(searchText: query)).isEmpty, "query \(query)")
        }
    }

    @Test func labelSearchFoldsNonASCIICaseAndDiacritics() throws {
        let store = try DatabaseStore(path: ":memory:")
        let menu = try store.insertOrBump(clip("menu photo", updatedAt: 1))
        let pastry = try store.insertOrBump(clip("pastry photo", updatedAt: 2))
        try store.setLabels(clipID: menu.id, customTitle: "Café Menu", keywords: [])
        try store.setLabels(clipID: pastry.id, customTitle: nil, keywords: ["ÉCLAIR"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "cafe")).map(\.id) == [menu.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "éclair")).map(\.id) == [pastry.id])
    }

    @Test func manyNewerLabeledClipsDoNotHideAnOlderLabelMatch() throws {
        let store = try DatabaseStore(path: ":memory:")
        let target = try store.insertOrBump(clip("target", updatedAt: 1))
        try store.setLabels(clipID: target.id, customTitle: nil, keywords: ["a_b"])
        for index in 0..<5 {
            let newer = try store.insertOrBump(clip("newer \(index)", updatedAt: 10 + Double(index)))
            try store.setLabels(clipID: newer.id, customTitle: nil, keywords: ["axb"])
        }
        #expect(try store.fetchClips(query: ClipQuery(searchText: "a_b", limit: 2)).map(\.id) == [target.id])
    }

    @Test func pinboardScopedSearchMatchesLabelsInThatPinboardOnly() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(clip("meeting agenda", updatedAt: 1))
        let saved = try store.createPinboard(name: "Saved")
        let other = try store.createPinboard(name: "Other")
        try store.assign(clipID: item.id, toPinboard: saved.id)
        try store.assign(clipID: item.id, toPinboard: other.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: saved.id)).first)
        try store.setLabels(clipID: copy.id, customTitle: nil, keywords: ["standup"])

        #expect(try store.fetchClips(query: ClipQuery(searchText: "standup", pinboardID: saved.id)).map(\.id) == [copy.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "standup", pinboardID: other.id)).isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(searchText: "standup")).map(\.id) == [copy.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "standup", kind: .image, pinboardID: saved.id)).isEmpty)
    }

    @Test func mcpPinboardItemsAcceptQueryAndReportLabels() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(clip("sample text", updatedAt: 1))
        _ = try store.insertOrBump(clip("other text", updatedAt: 2))
        let board = try store.createPinboard(name: "Saved")
        try store.assign(clipID: item.id, toPinboard: board.id)
        try store.assign(clipID: try #require(try store.fetchClips(query: ClipQuery(searchText: "other")).first).id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(searchText: "sample", pinboardID: board.id)).first)
        try store.setLabels(clipID: copy.id, customTitle: "Greeting", keywords: ["hello"])

        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_pinboard_items","arguments":{"pinboard_name":"saved","query":"hello"}}}"#
        let response = try #require(MCPServer(store: store).handleMessage(Data(request.utf8)))
        let object = try #require(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        let content = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        let clips = try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [[String: Any]])
        #expect(clips.count == 1)
        #expect(clips.first?["custom_title"] as? String == "Greeting")
        #expect(clips.first?["keywords"] as? [String] == ["hello"])
    }

    // MARK: - Keyword parsing

    @Test func parseKeywordsSplitsTrimsAndDedupes() {
        #expect(ClipLabels.parseKeywords("alpha, beta,gamma") == ["alpha", "beta", "gamma"])
        #expect(ClipLabels.parseKeywords("貓咪，迷因、反應") == ["貓咪", "迷因", "反應"])
        #expect(ClipLabels.parseKeywords("one two\nthree\tfour") == ["one", "two", "three", "four"])
        #expect(ClipLabels.parseKeywords("Cat, cat, CAT, dog") == ["Cat", "dog"])
        #expect(ClipLabels.parseKeywords(" , ,， 、 ") == [])
        #expect(ClipLabels.parseKeywords("") == [])
        #expect(ClipLabels.normalize(["  a ", "", "A", "b"]) == ["a", "b"])
    }

    @Test func splitFinishedKeywordsKeepsTextAfterLastSeparator() {
        #expect(ClipLabels.splitFinishedKeywords("alpha") == ([], "alpha"))
        #expect(ClipLabels.splitFinishedKeywords("alpha,") == (["alpha"], ""))
        #expect(ClipLabels.splitFinishedKeywords("alpha，beta、gam") == (["alpha", "beta"], "gam"))
        #expect(ClipLabels.splitFinishedKeywords("alpha be") == (["alpha"], "be"))
    }

    @Test func matchesLabelsIsCaseDiacriticAndCJKInsensitive() {
        let item = ClipItem(kind: .text, contentHash: "h", textContent: "x", title: "x", customTitle: "Café Menu", keywords: ["設計稿"])
        #expect(ClipLabels.matchesLabels(item, query: "cafe"))
        #expect(ClipLabels.matchesLabels(item, query: "MENU"))
        #expect(ClipLabels.matchesLabels(item, query: "計"))
        #expect(!ClipLabels.matchesLabels(item, query: "tea"))
        #expect(!ClipLabels.matchesLabels(item, query: "  "))
        let plain = ClipItem(kind: .text, contentHash: "p", textContent: "cafe", title: "cafe")
        #expect(ClipLabels.rankLabelMatchesFirst([plain, item], query: "cafe").map(\.contentHash) == ["h", "p"])
    }

    // MARK: - Editor keys

    @Test func editorKeysMapEnterEscSpaceAndBackspace() {
        #expect(ClipLabels.editorKey(keyCode: 36, isKeywordField: false, fieldIsEmpty: false, hasMarkedText: false) == .save)
        #expect(ClipLabels.editorKey(keyCode: 76, isKeywordField: true, fieldIsEmpty: true, hasMarkedText: false) == .save)
        #expect(ClipLabels.editorKey(keyCode: 53, isKeywordField: true, fieldIsEmpty: false, hasMarkedText: false) == .cancel)
        #expect(ClipLabels.editorKey(keyCode: 49, isKeywordField: true, fieldIsEmpty: false, hasMarkedText: false) == .commitToken)
        #expect(ClipLabels.editorKey(keyCode: 49, isKeywordField: false, fieldIsEmpty: false, hasMarkedText: false) == .passThrough)
        #expect(ClipLabels.editorKey(keyCode: 51, isKeywordField: true, fieldIsEmpty: true, hasMarkedText: false) == .deleteLastChip)
        #expect(ClipLabels.editorKey(keyCode: 51, isKeywordField: true, fieldIsEmpty: false, hasMarkedText: false) == .passThrough)
        #expect(ClipLabels.editorKey(keyCode: 51, isKeywordField: false, fieldIsEmpty: true, hasMarkedText: false) == .passThrough)
        #expect(ClipLabels.editorKey(keyCode: 9, isKeywordField: true, fieldIsEmpty: true, hasMarkedText: false, command: true) == .passThrough)
    }

    @Test func editorKeysAllBelongToTheInputMethodWhileComposing() {
        for keyCode: UInt16 in [36, 76, 53, 49, 51, 0] {
            for isKeywordField in [true, false] {
                for fieldIsEmpty in [true, false] {
                    #expect(ClipLabels.editorKey(keyCode: keyCode, isKeywordField: isKeywordField, fieldIsEmpty: fieldIsEmpty, hasMarkedText: true) == .passThrough)
                }
            }
        }
    }

    // MARK: - Drawer shortcut

    @Test func commandRMapsToEditLabels() {
        let empty = ShortcutContext(searchIsEmpty: true, searchIsEditing: true)
        let selected = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, searchHasSelection: true)
        let marked = ShortcutContext(searchIsEmpty: true, searchIsEditing: true, hasMarkedText: true)
        #expect(ShortcutDispatcher.action(keyCode: 15, command: true, shift: false, context: empty) == .editLabels)
        #expect(ShortcutDispatcher.action(keyCode: 15, command: true, shift: false, context: selected) == .editLabels)
        #expect(ShortcutDispatcher.action(keyCode: 15, command: true, shift: true, context: empty) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 15, command: false, shift: false, context: empty) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 15, command: true, shift: false, context: marked) == .none)
    }

    // MARK: - Failure paths

    private func backupPath(beside path: String) -> String { path + ".before-labels.bak" }

    @Test func migrationBacksUpTheDatabaseFirstAndOnlyOnce() throws {
        let path = try writeOldSchemaDatabase()
        do {
            let store = try DatabaseStore(path: path)
            #expect(store.labelMigrationWarning == nil)
        }
        let backup = backupPath(beside: path)
        #expect(FileManager.default.fileExists(atPath: backup))
        #expect(!columnNames(backup).contains("custom_title"))
        let old = try DatabaseStore(path: backup, readOnly: true)
        #expect(try old.getClip(id: "history-1")?.textContent == "sample history text")
        #expect(try old.getClip(id: "board-1")?.urlHost == "example.com")
        let firstBackup = try Data(contentsOf: URL(fileURLWithPath: backup))

        // Later launches do not migrate again and leave the original backup untouched.
        let reopened = try DatabaseStore(path: path)
        try reopened.setLabels(clipID: "history-1", customTitle: "Changed", keywords: [])
        _ = try DatabaseStore(path: path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: backup)) == firstBackup)
    }

    @Test func failedBackupSkipsLabelMigrationAndKeepsTheDatabaseUsable() throws {
        let path = try writeOldSchemaDatabase()
        // A directory where the backup file belongs makes the backup fail.
        try FileManager.default.createDirectory(atPath: backupPath(beside: path), withIntermediateDirectories: true)
        let store = try DatabaseStore(path: path)
        #expect(store.labelMigrationWarning != nil)
        #expect(!columnNames(path).contains("custom_title"))
        #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == ["history-1"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "sample")).map(\.id) == ["history-1"])
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: "board")).map(\.id) == ["board-1"])
        #expect(throws: (any Error).self) {
            try store.setLabels(clipID: "history-1", customTitle: "Title", keywords: [])
        }
        // History writes and pinning still work without the label columns.
        try store.insertOrBump(clip("another clip", updatedAt: 30))
        try store.assign(clipID: "history-1", toPinboard: "board")
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: "board")).count == 2)
        #expect(try store.fetchClips(query: ClipQuery()).count == 2)
    }

    @Test func savingLabelsForAMissingClipDoesNotThrowOrChangeOthers() throws {
        let store = try DatabaseStore(path: try tempDatabasePath())
        let item = try store.insertOrBump(clip("kept text", updatedAt: 10))
        try store.setLabels(clipID: "missing", customTitle: "Nobody", keywords: ["none"])
        #expect(try store.getClip(id: item.id)?.customTitle == nil)
    }
}
