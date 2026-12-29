import Foundation
import SQLite3
import Testing
@testable import ClipdeckCore

private func tempDatabasePath() throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-batch4-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("clipdeck.sqlite").path
}

private func clip(_ text: String, kind: ClipKind = .text, updatedAt: Date = Date()) -> ClipItem {
    ClipItem(
        kind: kind,
        contentHash: ClipDraft.contentHash(forText: text),
        textContent: text,
        title: text,
        byteSize: text.utf8.count,
        createdAt: updatedAt,
        updatedAt: updatedAt
    )
}

private func pinboardTexts(_ store: DatabaseStore, _ pinboardID: String) throws -> [String] {
    try store.fetchClips(query: ClipQuery(pinboardID: pinboardID)).map(\.textContent)
}

private func pinboardIDs(_ store: DatabaseStore, _ pinboardID: String) throws -> [String] {
    try store.fetchClips(query: ClipQuery(pinboardID: pinboardID)).map(\.id)
}

private func pinboardColumns(_ path: String) -> [String] {
    var db: OpaquePointer?
    guard sqlite3_open(path, &db) == SQLITE_OK else { return [] }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "PRAGMA table_info(pinboard_items);", -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    var names: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        names.append(String(cString: sqlite3_column_text(stmt, 1)))
    }
    return names
}

/// Stored `position` of each clip in a pinboard, read with raw SQLite.
private func storedPositions(_ path: String, pinboardID: String) -> [String: Int] {
    var db: OpaquePointer?
    guard sqlite3_open(path, &db) == SQLITE_OK else { return [:] }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT clip_id, position FROM pinboard_items WHERE pinboard_id = '\(pinboardID)';", -1, &stmt, nil) == SQLITE_OK else { return [:] }
    defer { sqlite3_finalize(stmt) }
    var positions: [String: Int] = [:]
    while sqlite3_step(stmt) == SQLITE_ROW {
        positions[String(cString: sqlite3_column_text(stmt, 0))] = Int(sqlite3_column_int(stmt, 1))
    }
    return positions
}

/// A database written after rich text existed but before pinboard items had a position.
private func writePrePositionDatabase() throws -> String {
    let path = try tempDatabasePath()
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    let schema = """
    CREATE TABLE clips (rowid INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE,
        text_content TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL DEFAULT '', url_host TEXT, code_language TEXT, color_hex TEXT,
        image_path TEXT, thumbnail_path TEXT, file_paths_json TEXT NOT NULL DEFAULT '[]', ocr_text TEXT, source_app_name TEXT, source_bundle_id TEXT,
        byte_size INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL, use_count INTEGER NOT NULL DEFAULT 1,
        custom_title TEXT, keywords_json TEXT NOT NULL DEFAULT '[]', in_history INTEGER NOT NULL DEFAULT 1, rtf_data BLOB, html_data TEXT);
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
    INSERT INTO meta VALUES ('rich_text_migrated', '1');
    CREATE TABLE pinboard_items (pinboard_id TEXT NOT NULL, clip_id TEXT NOT NULL, pinned_at REAL NOT NULL, PRIMARY KEY (pinboard_id, clip_id),
        FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE, FOREIGN KEY (clip_id) REFERENCES clips(id) ON DELETE CASCADE);
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, in_history)
        VALUES ('history-1', 'text', 'hash-h', 'history text', 'history text', 1, 40, 1);
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, in_history)
        VALUES ('board-a', 'text', 'hash-a', 'alpha', 'alpha', 1, 30, 0);
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, in_history)
        VALUES ('board-b', 'text', 'hash-b', 'bravo', 'bravo', 2, 10, 0);
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, in_history)
        VALUES ('board-c', 'text', 'hash-c', 'charlie', 'charlie', 3, 20, 0);
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, in_history)
        VALUES ('other-d', 'text', 'hash-d', 'delta', 'delta', 4, 5, 0);
    INSERT INTO pinboards (id, name, created_at) VALUES ('board', 'Board', 1);
    INSERT INTO pinboards (id, name, sort_order, created_at) VALUES ('other', 'Other', 1, 2);
    INSERT INTO pinboard_items VALUES ('board', 'board-a', 5);
    INSERT INTO pinboard_items VALUES ('board', 'board-b', 6);
    INSERT INTO pinboard_items VALUES ('board', 'board-c', 7);
    INSERT INTO pinboard_items VALUES ('other', 'other-d', 8);
    """
    #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    return path
}

// MARK: - #14 Multi-select

@Suite("#14 Multi-select state")
struct MultiSelectStateTests {
    private let ids = ["a", "b", "c", "d", "e"]

    private func state(selected: Int) -> DrawerState {
        var state = DrawerState()
        state.setItemsCount(ids.count)
        state.setSingleSelection(index: selected, clipID: ids[selected])
        return state
    }

    @Test("A single selection is not a multi-selection")
    func singleSelection() {
        let state = state(selected: 1)
        #expect(state.selectedIndex == 1)
        #expect(state.selectedClipIDs == ["b"])
        #expect(state.selectionAnchorIndex == 1)
        #expect(!state.isMultiSelecting)
    }

    @Test("⌘-click adds to the selected card and removes again")
    func toggle() {
        var state = state(selected: 1)
        state.toggleSelection(clipID: "d", at: 3, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "d"])
        #expect(state.selectedIndex == 3)
        #expect(state.isMultiSelecting)

        state.toggleSelection(clipID: "a", at: 0, allIDs: ids)
        #expect(state.selectedClipIDs == ["a", "b", "d"])

        state.toggleSelection(clipID: "a", at: 0, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "d"])
        #expect(state.selectedIndex == 3)

        // Removing the focused card moves focus to the last remaining one.
        state.toggleSelection(clipID: "d", at: 3, allIDs: ids)
        #expect(state.selectedClipIDs == ["b"])
        #expect(state.selectedIndex == 1)
        #expect(!state.isMultiSelecting)
    }

    @Test("⌘-click starts from the card selected by the keyboard")
    func toggleAfterKeyboardMove() {
        var state = state(selected: 0)
        state.moveSelection(delta: 2)
        state.toggleSelection(clipID: "e", at: 4, allIDs: ids)
        #expect(state.selectedClipIDs == ["c", "e"])
    }

    @Test("⇧-click selects a range from the anchor in either direction")
    func range() {
        var state = state(selected: 1)
        state.selectRange(to: 3, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "c", "d"])
        #expect(state.selectionAnchorIndex == 1)
        #expect(state.selectedIndex == 3)

        state.selectRange(to: 0, allIDs: ids)
        #expect(state.selectedClipIDs == ["a", "b"])
        #expect(state.selectionAnchorIndex == 1)

        state.selectRange(to: 99, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "c", "d", "e"])
        #expect(state.selectedIndex == 4)
    }

    @Test("⇧← and ⇧→ grow and shrink the range and stop at the ends")
    func extend() {
        var state = state(selected: 2)
        state.extendSelection(delta: -1, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "c"])
        #expect(state.selectedIndex == 1)
        state.extendSelection(delta: -1, allIDs: ids)
        #expect(state.selectedClipIDs == ["a", "b", "c"])
        state.extendSelection(delta: -1, allIDs: ids)
        #expect(state.selectedClipIDs == ["a", "b", "c"])
        #expect(state.selectedIndex == 0)
        state.extendSelection(delta: 1, allIDs: ids)
        #expect(state.selectedClipIDs == ["b", "c"])
        state.extendSelection(delta: 1, allIDs: ids)
        state.extendSelection(delta: 1, allIDs: ids)
        state.extendSelection(delta: 1, allIDs: ids)
        state.extendSelection(delta: 1, allIDs: ids)
        #expect(state.selectedClipIDs == ["c", "d", "e"])
        #expect(state.selectedIndex == 4)

        var empty = DrawerState()
        empty.extendSelection(delta: 1, allIDs: [])
        #expect(empty.selectedClipIDs.isEmpty)
    }

    @Test("⌘A selects every card")
    func selectAll() {
        var state = state(selected: 2)
        state.selectAll(allIDs: ids)
        #expect(state.selectedClipIDs == ids)
        #expect(state.isMultiSelecting)
        #expect(state.selectedIndex == 2)
    }

    @Test("Changing tabs, resetting filters or clearing ends the multi-selection")
    func clearing() {
        var state = state(selected: 0)
        state.selectAll(allIDs: ids)
        state.cyclePinboard(pinboardIDs: ["p1"], delta: 1)
        #expect(state.selectedClipIDs.isEmpty)
        #expect(state.selectionAnchorIndex == nil)

        state.selectAll(allIDs: ids)
        state.resetFilters()
        #expect(state.selectedClipIDs.isEmpty)
        #expect(state.selectionAnchorIndex == nil)

        state.selectAll(allIDs: ids)
        state.clearMultiSelection()
        #expect(!state.isMultiSelecting)
        #expect(state.selectedClipIDs.isEmpty)
    }
}

@Suite("#14 Multi-select shortcuts")
struct MultiSelectShortcutTests {
    private let idle = ShortcutContext(searchIsEmpty: true, searchIsEditing: false)
    private let editingEmpty = ShortcutContext(searchIsEmpty: true, searchIsEditing: true)
    private let editingQuery = ShortcutContext(searchIsEmpty: false, searchIsEditing: true)
    private let composing = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, hasMarkedText: true)

    @Test("⇧← and ⇧→ extend the selection unless a search is being edited")
    func extendSelection() {
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: true, context: idle) == .extendSelectionLeft)
        #expect(ShortcutDispatcher.action(keyCode: 124, command: false, shift: true, context: idle) == .extendSelectionRight)
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: true, context: editingEmpty) == .extendSelectionLeft)
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: true, context: editingQuery) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 124, command: false, shift: true, context: composing) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 124, command: false, shift: true, option: true, context: idle) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 123, command: false, shift: false, context: idle) == .moveLeft)
        #expect(ShortcutDispatcher.action(keyCode: 123, command: true, shift: false, context: idle) == .previousPinboard)
    }

    @Test("⌘A selects all cards unless a non-empty search is being edited")
    func selectAll() {
        #expect(ShortcutDispatcher.action(keyCode: 0, command: true, shift: false, context: idle) == .selectAll)
        #expect(ShortcutDispatcher.action(keyCode: 0, command: true, shift: false, context: editingEmpty) == .selectAll)
        #expect(ShortcutDispatcher.action(keyCode: 0, command: true, shift: false, context: editingQuery) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 0, command: true, shift: false, context: composing) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 0, command: false, shift: false, context: idle) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 0, command: true, shift: true, context: idle) == .none)
    }
}

@Suite("#14 Bulk paste planning")
struct BulkPastePlannerTests {
    @Test("No clips or one clip")
    func emptyAndSingle() {
        let one = clip("only")
        #expect(BulkPastePlanner.plan(for: []) == .empty)
        #expect(BulkPastePlanner.plan(for: [one]) == .single(one))
    }

    @Test("Several text, code, link and color clips join with newlines")
    func joinedText() {
        let items = [clip("first line"), clip("let x = 1", kind: .code), clip("https://example.com", kind: .link), clip("#88C0D0", kind: .color)]
        #expect(BulkPastePlanner.plan(for: items) == .joinedText(text: "first line\nlet x = 1\nhttps://example.com\n#88C0D0", notice: nil))
    }

    @Test("Several images and files stay separate items")
    func separateMedia() {
        let image = clip("shot.png", kind: .image)
        let file = clip("report.pdf", kind: .file)
        #expect(BulkPastePlanner.plan(for: [image, file]) == .separateMedia([image, file]))
    }

    @Test("A mixed selection pastes the text and explains what was left out")
    func mixed() {
        let items = [clip("note"), clip("shot.png", kind: .image), clip("https://example.com", kind: .link)]
        guard case .joinedText(let text, let notice) = BulkPastePlanner.plan(for: items) else {
            Issue.record("expected joined text")
            return
        }
        #expect(text == "note\nhttps://example.com")
        #expect(notice == "Pasted text only. Drag the image or file in separately.")

        let twoMedia = [clip("a"), clip("x.png", kind: .image), clip("y.pdf", kind: .file)]
        guard case .joinedText(_, let plural) = BulkPastePlanner.plan(for: twoMedia) else {
            Issue.record("expected joined text")
            return
        }
        #expect(plural == "Pasted text only. Drag the 2 images and files in separately.")
    }
}

@Suite("#14 Bulk delete and undo")
struct BulkDeleteTests {
    @Test("Deleting several clips is one undo entry that restores all of them")
    func bulkDeleteUndo() throws {
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, mediaDirectory: FileManager.default.temporaryDirectory)
        let history = try store.insertOrBump(clip("history one"))
        let p1 = try store.insertOrBump(clip("pinned one"))
        let p2 = try store.insertOrBump(clip("pinned two"))
        let p3 = try store.insertOrBump(clip("pinned three"))
        let board = try store.createPinboard(name: "Board")
        try store.bulkAssign(clipIDs: [p1.id, p2.id, p3.id], toPinboard: board.id)
        let copies = try pinboardIDs(store, board.id)
        #expect(try pinboardTexts(store, board.id) == ["pinned one", "pinned two", "pinned three"])

        var snapshots: [DeletedClipSnapshot] = []
        for id in [history.id, copies[0], copies[1]] {
            let item = try #require(try store.getClip(id: id))
            try store.deleteClip(id: id)
            snapshots.append(DeletedClipSnapshot(item: item, pinboardIDs: item.pinboardIDs))
        }
        undo.record(.deleteClips(snapshots))
        #expect(undo.lastSummary == "Delete 3 Clips")
        #expect(try pinboardTexts(store, board.id) == ["pinned three"])
        #expect(try store.getClip(id: history.id) == nil)

        let entry = try #require(undo.pop())
        guard case .deleteClips(let saved) = entry else { Issue.record("unexpected entry \(entry)"); return }
        try store.restoreClips(saved)
        undo.discard(entry)
        #expect(!undo.canUndo)
        #expect(try store.getClip(id: history.id)?.textContent == "history one")
        #expect(try pinboardIDs(store, board.id) == copies)
    }
}

// MARK: - #19 Create pinboard shortcut

@Suite("#19 Create pinboard shortcut")
struct CreatePinboardShortcutTests {
    @Test("⇧⌘N creates a pinboard, also while a search is being edited")
    func createPinboard() {
        let idle = ShortcutContext(searchIsEmpty: true, searchIsEditing: false)
        let searching = ShortcutContext(searchIsEmpty: false, searchIsEditing: true)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, context: idle) == .createPinboard)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, context: searching) == .createPinboard)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: false, context: idle) == .createItem)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, option: true, context: idle) == .none)
    }

    @Test("⇧⌘N belongs to the input method while it is composing")
    func respectsIME() {
        let composing = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, hasMarkedText: true)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, context: composing) == .none)
        let composingEmpty = ShortcutContext(searchIsEmpty: true, searchIsEditing: true, hasMarkedText: true)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, context: composingEmpty) == .none)
    }
}

// MARK: - #20 Reorder and move pinned items

@Suite("#20 Pinboard order migration")
struct PinboardOrderMigrationTests {
    @Test("Migrating backs up once and numbers items in their previous order")
    func migrationBacksUpOnce() throws {
        let path = try writePrePositionDatabase()
        let backup = path + ".before-pinboard-order.bak"
        do {
            let store = try DatabaseStore(path: path)
            #expect(store.pinboardOrderMigrationWarning == nil)
            #expect(try store.metaValue(DatabaseStore.pinboardOrderMigratedKey) == "1")
            #expect(try pinboardIDs(store, "board") == ["board-a", "board-c", "board-b"])
            #expect(try pinboardIDs(store, "other") == ["other-d"])
            #expect(try store.getClip(id: "history-1")?.textContent == "history text")
        }
        #expect(FileManager.default.fileExists(atPath: backup))
        #expect(!pinboardColumns(backup).contains("position"))
        #expect(pinboardColumns(path).contains("position"))
        #expect(storedPositions(path, pinboardID: "board") == ["board-a": 0, "board-c": 1, "board-b": 2])
        #expect(storedPositions(path, pinboardID: "other") == ["other-d": 0])
        let old = try DatabaseStore(path: backup, readOnly: true)
        #expect(try pinboardIDs(old, "board").count == 3)
        let firstBackup = try Data(contentsOf: URL(fileURLWithPath: backup))

        // Later launches neither back up again nor renumber a custom order.
        let reopened = try DatabaseStore(path: path)
        try reopened.reorderPinboardClip(clipID: "board-b", inPinboard: "board", toIndex: 0)
        _ = try DatabaseStore(path: path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: backup)) == firstBackup)
        #expect(try pinboardIDs(DatabaseStore(path: path), "board") == ["board-b", "board-a", "board-c"])
    }

    @Test("A failed backup skips the migration and keeps recency order")
    func failedBackupSkipsMigration() throws {
        let path = try writePrePositionDatabase()
        try FileManager.default.createDirectory(atPath: path + ".before-pinboard-order.bak", withIntermediateDirectories: true)
        let store = try DatabaseStore(path: path)
        #expect(store.pinboardOrderMigrationWarning != nil)
        #expect(!pinboardColumns(path).contains("position"))
        #expect(try store.metaValue(DatabaseStore.pinboardOrderMigratedKey) == nil)
        #expect(try pinboardIDs(store, "board") == ["board-a", "board-c", "board-b"])
        #expect(throws: DatabaseError.self) {
            try store.reorderPinboardClip(clipID: "board-b", inPinboard: "board", toIndex: 0)
        }
        try store.assign(clipID: "history-1", toPinboard: "board")
        #expect(try pinboardIDs(store, "board").count == 4)
    }

    @Test("A read-only open of an unmigrated database still lists pinboards")
    func readOnlyUnmigrated() throws {
        let path = try writePrePositionDatabase()
        let store = try DatabaseStore(path: path, readOnly: true)
        #expect(try pinboardIDs(store, "board") == ["board-a", "board-c", "board-b"])
    }

    @Test("A new database needs no backup")
    func freshDatabase() throws {
        let path = try tempDatabasePath()
        let store = try DatabaseStore(path: path)
        #expect(store.pinboardOrderMigrationWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: path + ".before-pinboard-order.bak"))
        #expect(pinboardColumns(path).contains("position"))
        #expect(try store.metaValue(DatabaseStore.pinboardOrderMigratedKey) == "1")
    }
}

@Suite("#20 Reorder and move pinned items")
struct PinboardReorderTests {
    @Test("New pinboard items go to the front")
    func newItemsFirst() throws {
        let store = try DatabaseStore(path: ":memory:")
        let board = try store.createPinboard(name: "Board")
        for text in ["one", "two", "three"] {
            try store.assign(clipID: try store.insertOrBump(clip(text)).id, toPinboard: board.id)
        }
        #expect(try pinboardTexts(store, board.id) == ["three", "two", "one"])
    }

    @Test("A reorder persists across reopening the database")
    func reorderPersists() throws {
        let path = try tempDatabasePath()
        let boardID: String
        do {
            let store = try DatabaseStore(path: path)
            let board = try store.createPinboard(name: "Board")
            boardID = board.id
            let ids = try ["a", "b", "c"].map { try store.insertOrBump(clip($0)).id }
            try store.bulkAssign(clipIDs: ids, toPinboard: board.id)
            let copies = try pinboardIDs(store, board.id)
            #expect(try pinboardTexts(store, board.id) == ["a", "b", "c"])

            try store.reorderPinboardClip(clipID: copies[2], inPinboard: board.id, toIndex: 0)
            #expect(try pinboardTexts(store, board.id) == ["c", "a", "b"])
            try store.reorderPinboardClip(clipID: copies[2], inPinboard: board.id, toIndex: 1)
            #expect(try pinboardTexts(store, board.id) == ["a", "c", "b"])
        }
        let reopened = try DatabaseStore(path: path)
        #expect(try pinboardTexts(reopened, boardID) == ["a", "c", "b"])

        let copies = try pinboardIDs(reopened, boardID)
        try reopened.reorderPinboardClip(clipID: copies[0], inPinboard: boardID, toIndex: 99)
        #expect(try pinboardTexts(reopened, boardID) == ["c", "b", "a"])
        try reopened.reorderPinboardClip(clipID: copies[0], inPinboard: boardID, toIndex: -3)
        #expect(try pinboardTexts(reopened, boardID) == ["a", "c", "b"])
        #expect(throws: ClipRestoreError.clipMissing) {
            try reopened.reorderPinboardClip(clipID: "missing", inPinboard: boardID, toIndex: 0)
        }
    }

    @Test("Moving to another pinboard relinks the item, and a duplicate target only removes the source")
    func moveClip() throws {
        let store = try DatabaseStore(path: ":memory:")
        let source = try store.createPinboard(name: "Source")
        let target = try store.createPinboard(name: "Target")
        let x = try store.insertOrBump(clip("x"))
        let y = try store.insertOrBump(clip("y"))
        try store.bulkAssign(clipIDs: [x.id, y.id], toPinboard: source.id)
        try store.assign(clipID: y.id, toPinboard: target.id)
        let sourceCopies = try pinboardIDs(store, source.id)
        #expect(try pinboardTexts(store, source.id) == ["x", "y"])

        try store.moveClip(id: sourceCopies[0], fromPinboard: source.id, toPinboard: target.id)
        #expect(try pinboardTexts(store, source.id) == ["y"])
        #expect(try pinboardTexts(store, target.id) == ["x", "y"])
        #expect(try pinboardIDs(store, target.id).first == sourceCopies[0])

        // The target already holds "y": no duplicate, and the source copy is gone.
        try store.moveClip(id: sourceCopies[1], fromPinboard: source.id, toPinboard: target.id)
        #expect(try pinboardTexts(store, source.id).isEmpty)
        #expect(try pinboardTexts(store, target.id) == ["x", "y"])
        #expect(try store.getClip(id: sourceCopies[1]) == nil)
        #expect(try store.totalClipCount() == 2)

        #expect(throws: ClipRestoreError.clipMissing) {
            try store.moveClip(id: sourceCopies[0], fromPinboard: source.id, toPinboard: target.id)
        }
        #expect(throws: ClipRestoreError.pinboardMissing) {
            try store.moveClip(id: sourceCopies[0], fromPinboard: target.id, toPinboard: "missing")
        }
        #expect(try pinboardTexts(store, target.id) == ["x", "y"])
    }

    @Test("Bulk assign copies every clip in order, skips duplicates and rolls back on failure")
    func bulkAssign() throws {
        let store = try DatabaseStore(path: ":memory:")
        let board = try store.createPinboard(name: "Board")
        let other = try store.createPinboard(name: "Other")
        let ids = try ["a", "b", "c"].map { try store.insertOrBump(clip($0)).id }

        try store.bulkAssign(clipIDs: ids, toPinboard: board.id)
        #expect(try pinboardTexts(store, board.id) == ["a", "b", "c"])
        try store.bulkAssign(clipIDs: ids, toPinboard: board.id)
        #expect(try pinboardTexts(store, board.id) == ["a", "b", "c"])

        let rowsBefore = try store.allClipRows().count
        #expect(throws: ClipRestoreError.clipMissing) {
            try store.bulkAssign(clipIDs: [ids[0], "missing"], toPinboard: other.id)
        }
        #expect(throws: ClipRestoreError.pinboardMissing) {
            try store.bulkAssign(clipIDs: ids, toPinboard: "missing")
        }
        #expect(try pinboardTexts(store, other.id).isEmpty)
        #expect(try store.allClipRows().count == rowsBefore)
    }

    @Test("Bulk remove drops only the pinboard copies and rolls back on failure")
    func bulkRemove() throws {
        let store = try DatabaseStore(path: ":memory:")
        let board = try store.createPinboard(name: "Board")
        let ids = try ["a", "b", "c"].map { try store.insertOrBump(clip($0)).id }
        try store.bulkAssign(clipIDs: ids, toPinboard: board.id)
        let copies = try pinboardIDs(store, board.id)

        #expect(throws: ClipRestoreError.clipMissing) {
            try store.bulkRemove(clipIDs: [copies[0], "missing"], fromPinboard: board.id)
        }
        #expect(try pinboardTexts(store, board.id) == ["a", "b", "c"])

        try store.bulkRemove(clipIDs: [copies[0], copies[2]], fromPinboard: board.id)
        #expect(try pinboardTexts(store, board.id) == ["b"])
        #expect(try store.getClip(id: copies[0]) == nil)
        #expect(try store.totalClipCount() == 3)
        #expect(try store.fetchClips().map(\.textContent).sorted() == ["a", "b", "c"])
    }

    @Test("Deleting a pinboard drops its copies and leaves other pinboards and history in order")
    func deletePinboard() throws {
        let store = try DatabaseStore(path: ":memory:")
        let doomed = try store.createPinboard(name: "Doomed")
        let kept = try store.createPinboard(name: "Kept")
        let ids = try ["a", "b", "c"].map { try store.insertOrBump(clip($0)).id }
        try store.bulkAssign(clipIDs: ids, toPinboard: doomed.id)
        try store.bulkAssign(clipIDs: ids, toPinboard: kept.id)
        let keptCopies = try pinboardIDs(store, kept.id)
        try store.reorderPinboardClip(clipID: keptCopies[2], inPinboard: kept.id, toIndex: 0)
        let doomedCopies = try pinboardIDs(store, doomed.id)

        try store.deletePinboard(id: doomed.id)
        #expect(try !store.listPinboards().contains(where: { $0.id == doomed.id }))
        #expect(try pinboardTexts(store, doomed.id).isEmpty)
        for copy in doomedCopies {
            #expect(try store.getClip(id: copy) == nil)
        }
        #expect(try pinboardTexts(store, kept.id) == ["c", "a", "b"])
        #expect(try store.totalClipCount() == 3)
    }
}
