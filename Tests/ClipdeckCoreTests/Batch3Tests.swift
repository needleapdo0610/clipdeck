import Foundation
import SQLite3
import Testing
@testable import ClipdeckCore

private func tempDatabasePath() throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-batch3-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("clipdeck.sqlite").path
}

private let sampleRTF = Data(#"{\rtf1\ansi {\b Bold} text}"#.utf8)
private let sampleHTML = "<p><b>Bold</b> text</p>"

private func richClip(_ text: String, rtf: Data? = sampleRTF, html: String? = sampleHTML, updatedAt: Date = Date()) -> ClipItem {
    ClipItem(
        kind: .text,
        contentHash: ClipDraft.contentHash(forText: text),
        textContent: text,
        title: text,
        byteSize: text.utf8.count,
        createdAt: updatedAt,
        updatedAt: updatedAt,
        rtfData: rtf,
        htmlData: html
    )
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

/// A database written after titles and keywords existed but before rich text columns.
private func writePreRichTextDatabase() throws -> String {
    let path = try tempDatabasePath()
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    let schema = """
    CREATE TABLE clips (rowid INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE,
        text_content TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL DEFAULT '', url_host TEXT, code_language TEXT, color_hex TEXT,
        image_path TEXT, thumbnail_path TEXT, file_paths_json TEXT NOT NULL DEFAULT '[]', ocr_text TEXT, source_app_name TEXT, source_bundle_id TEXT,
        byte_size INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL, use_count INTEGER NOT NULL DEFAULT 1,
        custom_title TEXT, keywords_json TEXT NOT NULL DEFAULT '[]', in_history INTEGER NOT NULL DEFAULT 1);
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
    INSERT INTO clips (id, kind, content_hash, text_content, title, created_at, updated_at, use_count, custom_title, keywords_json, in_history)
        VALUES ('history-1', 'text', 'hash-1', 'sample history text', 'sample history text', 10, 20, 3, 'Saved', '["kept"]', 1);
    INSERT INTO clips (id, kind, content_hash, text_content, title, url_host, created_at, updated_at, in_history)
        VALUES ('board-1', 'link', 'hash-2', 'https://example.com/page', 'example.com', 'example.com', 11, 21, 0);
    INSERT INTO pinboards (id, name, created_at) VALUES ('board', 'Links', 1);
    INSERT INTO pinboard_items VALUES ('board', 'board-1', 5);
    """
    #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    return path
}

// MARK: - #2 Rich formatting

@Suite("#2 Preserve rich formatting")
struct RichFormattingTests {
    @Test("Migrating a pre-rich-text database backs it up once and keeps every clip")
    func migrationBacksUpOnce() throws {
        let path = try writePreRichTextDatabase()
        let backup = path + ".before-rich-text.bak"
        do {
            let store = try DatabaseStore(path: path)
            #expect(store.richTextMigrationWarning == nil)
            #expect(try store.metaValue(DatabaseStore.richTextMigratedKey) == "1")
            let history = try #require(try store.getClip(id: "history-1"))
            #expect(history.textContent == "sample history text")
            #expect(history.customTitle == "Saved")
            #expect(history.keywords == ["kept"])
            #expect(!history.hasRichFormatting)
            #expect(try store.fetchClips(query: ClipQuery(pinboardID: "board")).map(\.id) == ["board-1"])

            let inserted = try store.insertOrBump(richClip("formatted note"))
            let read = try #require(try store.getClip(id: inserted.id))
            #expect(read.rtfData == sampleRTF)
            #expect(read.htmlData == sampleHTML)
        }
        #expect(FileManager.default.fileExists(atPath: backup))
        #expect(columnNames(path).contains("rtf_data"))
        #expect(columnNames(path).contains("html_data"))
        #expect(!columnNames(backup).contains("rtf_data"))
        let old = try DatabaseStore(path: backup, readOnly: true)
        #expect(try old.getClip(id: "history-1")?.textContent == "sample history text")
        let firstBackup = try Data(contentsOf: URL(fileURLWithPath: backup))

        // Later launches neither migrate nor back up again.
        let reopened = try DatabaseStore(path: path)
        _ = try reopened.insertOrBump(richClip("another note"))
        _ = try DatabaseStore(path: path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: backup)) == firstBackup)
        #expect(try reopened.fetchClips(query: ClipQuery(searchText: "formatted")).first?.rtfData == sampleRTF)
    }

    @Test("A failed backup skips the migration and keeps the database usable as plain text")
    func failedBackupSkipsMigration() throws {
        let path = try writePreRichTextDatabase()
        try FileManager.default.createDirectory(atPath: path + ".before-rich-text.bak", withIntermediateDirectories: true)
        let store = try DatabaseStore(path: path)
        #expect(store.richTextMigrationWarning != nil)
        #expect(!columnNames(path).contains("rtf_data"))
        #expect(try store.metaValue(DatabaseStore.richTextMigratedKey) == nil)
        #expect(try store.fetchClips(query: ClipQuery(searchText: "sample")).map(\.id) == ["history-1"])

        let inserted = try store.insertOrBump(richClip("plain only"))
        let read = try #require(try store.getClip(id: inserted.id))
        #expect(read.textContent == "plain only")
        #expect(!read.hasRichFormatting)
        try store.assign(clipID: "history-1", toPinboard: "board")
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: "board")).count == 2)
    }

    @Test("A new database needs no backup")
    func freshDatabaseHasNoBackup() throws {
        let path = try tempDatabasePath()
        let store = try DatabaseStore(path: path)
        #expect(store.richTextMigrationWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: path + ".before-rich-text.bak"))
        #expect(columnNames(path).contains("rtf_data"))
    }

    @Test("Oversized or empty RTF falls back to plain text")
    func boundedRTF() {
        #expect(RichTextSupport.boundedRTF(nil) == nil)
        #expect(RichTextSupport.boundedRTF(Data()) == nil)
        #expect(RichTextSupport.boundedRTF(sampleRTF) == sampleRTF)
        let atLimit = Data(count: RichTextSupport.maxRichDataBytes)
        #expect(RichTextSupport.boundedRTF(atLimit) == atLimit)
        #expect(RichTextSupport.boundedRTF(Data(count: RichTextSupport.maxRichDataBytes + 1)) == nil)
        #expect(RichTextSupport.sanitizeHTML(String(repeating: "a", count: RichTextSupport.maxRichDataBytes + 1)) == nil)
        #expect(RichTextSupport.sanitizeHTML("") == nil)
        #expect(RichTextSupport.sanitizeHTML(nil) == nil)
    }

    @Test("Sanitizing HTML removes active content, handlers and remote sources")
    func sanitizeHTML() throws {
        let html = """
        <meta charset="utf-8"><link rel="stylesheet" href="https://cdn.example/a.css">
        <p onclick="steal()" class="note">Hello <b>world</b> conversion=5</p>
        <script type="text/javascript">alert('x')</script>
        <iframe src="https://evil.example/frame"></iframe>
        <object data="movie.swf">fallback</object><embed src="movie.swf">
        <img src="https://tracker.example/pixel.png" alt="remote"><img src='//cdn.example/b.png'>
        <img src="data:image/png;base64,AAAA" alt="inline">
        <div onmouseover='x()'>Bye</div>
        """
        let clean = try #require(RichTextSupport.sanitizeHTML(html))
        let lower = clean.lowercased()
        for banned in ["<script", "alert(", "<iframe", "evil.example", "<object", "<embed", "<link", "<meta", "onclick", "onmouseover", "tracker.example", "cdn.example"] {
            #expect(!lower.contains(banned), "\(banned) survived")
        }
        #expect(clean.contains("Hello <b>world</b> conversion=5"))
        #expect(clean.contains(#"class="note""#))
        #expect(clean.contains("data:image/png;base64,AAAA"))
        #expect(clean.contains("Bye"))
        #expect(RichTextSupport.sanitizeHTML("<script>only()</script>") == nil)
    }

    @Test("Pinning copies RTF and HTML into the pinboard copy")
    func pinningPreservesRichText() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(richClip("pin me"))
        let board = try store.createPinboard(name: "Notes")
        try store.assign(clipID: item.id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        #expect(copy.id != item.id)
        #expect(copy.rtfData == sampleRTF)
        #expect(copy.htmlData == sampleHTML)
    }

    @Test("Restoring a deleted clip keeps its formatting")
    func restorePreservesRichText() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(richClip("restore me"))
        let saved = try #require(try store.getClip(id: item.id))
        try store.deleteClip(id: item.id)
        try store.restoreClip(saved, pinboardIDs: [])
        let restored = try #require(try store.getClip(id: item.id))
        #expect(restored.rtfData == sampleRTF)
        #expect(restored.htmlData == sampleHTML)
    }

    @Test("A repeat copy replaces formatting only when it carries some; pruning keeps pinned formatting")
    func deduplicationAndPruning() throws {
        let store = try DatabaseStore(path: ":memory:")
        let first = try store.insertOrBump(richClip("same text", updatedAt: Date(timeIntervalSince1970: 10)))
        // A plain-only copy of the same text keeps the stored formatting.
        let bumped = try store.insertOrBump(richClip("same text", rtf: nil, html: nil))
        #expect(bumped.id == first.id)
        #expect(bumped.useCount == 2)
        #expect(bumped.rtfData == sampleRTF)
        // A formatted copy replaces it.
        let newRTF = Data(#"{\rtf1\ansi {\i Italic}}"#.utf8)
        let replaced = try store.insertOrBump(richClip("same text", rtf: newRTF, html: nil))
        #expect(replaced.id == first.id)
        #expect(replaced.rtfData == newRTF)
        #expect(replaced.htmlData == nil)
        #expect(try store.totalClipCount() == 1)

        let board = try store.createPinboard(name: "Keep")
        try store.assign(clipID: first.id, toPinboard: board.id)
        _ = try store.insertOrBump(richClip("newer", rtf: nil, html: nil, updatedAt: Date().addingTimeInterval(60)))
        try store.prune(policy: .countLimit, countLimit: 1, mediaDirectory: FileManager.default.temporaryDirectory)
        #expect(try store.fetchClips().map(\.textContent) == ["newer"])
        let pinned = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        #expect(pinned.rtfData == newRTF)
    }

    @Test("Drag and copy payloads carry RTF and HTML unless plain text is requested")
    func payloadIncludesRichText() {
        let item = richClip("payload")
        let rich = DragPayloadBuilder.payload(for: item)
        #expect(rich.types == [DragPayloadBuilder.clipIDType, DragPayloadBuilder.stringType, DragPayloadBuilder.rtfType, DragPayloadBuilder.htmlType])
        let plain = DragPayloadBuilder.payload(for: item, includeRichText: false)
        #expect(plain.types == [DragPayloadBuilder.clipIDType, DragPayloadBuilder.stringType])
        let unformatted = DragPayloadBuilder.payload(for: richClip("payload", rtf: nil, html: nil))
        #expect(unformatted.types == [DragPayloadBuilder.clipIDType, DragPayloadBuilder.stringType])
    }

    @Test("Old JSON without rich text fields still decodes")
    func codableBackwardCompatible() throws {
        let item = ClipItem(kind: .text, contentHash: "h", textContent: "x", title: "x")
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        object.removeValue(forKey: "rtfData")
        object.removeValue(forKey: "htmlData")
        let decoded = try JSONDecoder().decode(ClipItem.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.rtfData == nil)
        #expect(decoded.htmlData == nil)
        #expect(!decoded.hasRichFormatting)
    }
}

// MARK: - #33 / #34 Create and edit

@Suite("#33 #34 Create and edit text and links")
struct ClipEditingTests {
    @Test("⌘N creates and ⌘E edits, also while a search is being edited")
    func shortcuts() {
        let idle = ShortcutContext(searchIsEmpty: true, searchIsEditing: false)
        let searching = ShortcutContext(searchIsEmpty: false, searchIsEditing: true)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: false, context: idle) == .createItem)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: false, context: searching) == .createItem)
        #expect(ShortcutDispatcher.action(keyCode: 14, command: true, shift: false, context: idle) == .editItem)
        #expect(ShortcutDispatcher.action(keyCode: 14, command: true, shift: false, context: searching) == .editItem)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: true, context: idle) == .createPinboard)
        #expect(ShortcutDispatcher.action(keyCode: 14, command: true, shift: true, context: idle) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: false, shift: false, context: idle) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 14, command: true, shift: false, option: true, context: idle) == .none)
    }

    @Test("⌘N and ⌘E belong to the input method while it is composing")
    func shortcutsRespectIME() {
        let composing = ShortcutContext(searchIsEmpty: false, searchIsEditing: true, hasMarkedText: true)
        #expect(ShortcutDispatcher.action(keyCode: 45, command: true, shift: false, context: composing) == .none)
        #expect(ShortcutDispatcher.action(keyCode: 14, command: true, shift: false, context: composing) == .none)
    }

    @Test("Drafts validate empty input and links")
    func draftValidation() throws {
        #expect(throws: ClipDraftError.empty) { try ClipDraft.text("  \n ") }
        #expect(throws: ClipDraftError.empty) { try ClipDraft.link("") }
        #expect(throws: ClipDraftError.invalidURL) { try ClipDraft.link("not a url") }
        #expect(throws: ClipDraftError.invalidURL) { try ClipDraft.link("ftp://example.com/file") }
        let link = try ClipDraft.link("  https://www.example.com/docs  ")
        #expect(link.kind == .link)
        #expect(link.textContent == "https://www.example.com/docs")
        #expect(link.urlHost == "example.com")
        let text = try ClipDraft.text("Meeting notes", rtfData: sampleRTF, htmlData: "<p>Meeting notes</p><script>x()</script>")
        #expect(text.kind == .text)
        #expect(text.rtfData == sampleRTF)
        #expect(text.htmlData == "<p>Meeting notes</p>")
        #expect(text.contentHash == ClipDraft.contentHash(forText: "Meeting notes"))
    }

    @Test("A created clip matches a later copy of the same text")
    func createdClipDeduplicates() throws {
        let store = try DatabaseStore(path: ":memory:")
        let created = try store.insertOrBump(try ClipDraft.text("shared text").makeItem())
        let copied = try store.insertOrBump(richClip("shared text", rtf: nil, html: nil))
        #expect(copied.id == created.id)
        #expect(try store.totalClipCount() == 1)
    }

    @Test("Editing updates kind, text, hash, formatting and search in place")
    func updateInPlace() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(richClip("alpha original"))
        try store.setLabels(clipID: original.id, customTitle: "Label", keywords: ["k"])
        let before = try #require(try store.getClip(id: original.id))

        let draft = try ClipDraft.link("https://example.com/beta")
        try store.updateClipContent(
            clipID: original.id, kind: draft.kind, textContent: draft.textContent, title: draft.title,
            contentHash: draft.contentHash, rtfData: nil, htmlData: nil, colorHex: nil
        )
        let after = try #require(try store.getClip(id: original.id))
        #expect(after.kind == .link)
        #expect(after.textContent == "https://example.com/beta")
        #expect(after.contentHash == draft.contentHash)
        #expect(after.rtfData == nil)
        #expect(after.htmlData == nil)
        #expect(after.customTitle == "Label")
        #expect(after.createdAt == before.createdAt)
        #expect(after.updatedAt == before.updatedAt)
        #expect(try store.fetchClips(query: ClipQuery(searchText: "beta")).map(\.id) == [original.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "alpha")).isEmpty)

        let newRTF = Data(#"{\rtf1\ansi {\b gamma}}"#.utf8)
        try store.updateClipContent(clipID: original.id, draft: try ClipDraft.text("gamma text", rtfData: newRTF, htmlData: "<b>gamma</b>"))
        let rich = try #require(try store.getClip(id: original.id))
        #expect(rich.kind == .text)
        #expect(rich.rtfData == newRTF)
        #expect(rich.htmlData == "<b>gamma</b>")
        #expect(try store.fetchClips(query: ClipQuery(searchText: "gamma")).map(\.id) == [original.id])
    }

    @Test("Editing into content another clip holds is rejected and changes nothing")
    func duplicateContentRejected() throws {
        let store = try DatabaseStore(path: ":memory:")
        let first = try store.insertOrBump(richClip("first", rtf: nil, html: nil))
        _ = try store.insertOrBump(richClip("second", rtf: nil, html: nil))
        #expect(throws: ClipEditError.duplicateContent) {
            try store.updateClipContent(clipID: first.id, draft: try ClipDraft.text("second"))
        }
        #expect(try store.getClip(id: first.id)?.textContent == "first")
        #expect(throws: ClipRestoreError.clipMissing) {
            try store.updateClipContent(clipID: "missing", draft: try ClipDraft.text("third"))
        }
    }

    @Test("Editing a pinboard copy leaves history alone")
    func editPinboardCopy() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(richClip("shared", rtf: nil, html: nil))
        let board = try store.createPinboard(name: "Board")
        try store.assign(clipID: item.id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        try store.updateClipContent(clipID: copy.id, draft: try ClipDraft.text("edited copy"))
        #expect(try store.getClip(id: item.id)?.textContent == "shared")
        #expect(try store.getClip(id: copy.id)?.textContent == "edited copy")
        // History may now hold the copy's new text too, since the copy keeps its own hash.
        _ = try store.insertOrBump(richClip("edited copy", rtf: nil, html: nil))
        #expect(try store.totalClipCount() == 2)
    }

    @Test("Undoing a content edit restores the original clip")
    func undoEditContent() throws {
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, mediaDirectory: FileManager.default.temporaryDirectory)
        let inserted = try store.insertOrBump(richClip("before edit"))
        let previous = try #require(try store.getClip(id: inserted.id))

        try store.updateClipContent(clipID: inserted.id, draft: try ClipDraft.link("https://example.com/after"))
        undo.record(.editContent(previous: previous))
        #expect(undo.lastSummary == "Clip Edit")

        let entry = try #require(undo.pop())
        guard case .editContent(let saved) = entry else { Issue.record("unexpected entry \(entry)"); return }
        try store.restoreClipContent(saved)
        undo.discard(entry)
        let restored = try #require(try store.getClip(id: inserted.id))
        #expect(restored.kind == previous.kind)
        #expect(restored.textContent == "before edit")
        #expect(restored.title == previous.title)
        #expect(restored.contentHash == previous.contentHash)
        #expect(restored.rtfData == sampleRTF)
        #expect(restored.htmlData == sampleHTML)
        #expect(restored.urlHost == nil)
        #expect(try store.fetchClips(query: ClipQuery(searchText: "before")).map(\.id) == [inserted.id])
        #expect(!undo.canUndo)
    }

    @Test("Only text, code, link and color clips are editable")
    func editableKinds() {
        for kind in ClipKind.allCases {
            let item = ClipItem(kind: kind, contentHash: "h", textContent: "x", title: "x")
            #expect(item.isContentEditable == [ClipKind.text, .code, .link, .color].contains(kind))
        }
    }
}

// MARK: - #37 Color editing

@Suite("#37 Edit colors")
struct ColorEditingTests {
    @Test("Valid HEX input is normalized to uppercase #RRGGBB or #RRGGBBAA")
    func validHex() {
        #expect(ColorValidator.normalizedHex("#abc") == "#AABBCC")
        #expect(ColorValidator.normalizedHex("abc") == "#AABBCC")
        #expect(ColorValidator.normalizedHex("#112233") == "#112233")
        #expect(ColorValidator.normalizedHex("112233") == "#112233")
        #expect(ColorValidator.normalizedHex("#112233ff") == "#112233FF")
        #expect(ColorValidator.normalizedHex("  #88c0d0 ") == "#88C0D0")
        #expect(ColorValidator.isValid("#ABCDEF"))
    }

    @Test("Invalid HEX input is rejected")
    func invalidHex() {
        for input in ["", "#", "#ab", "#abcd", "#12345", "#1234567", "#123456789", "#ggg", "12 34 56", "##abc", "rgb(1,2,3)", "#１２３"] {
            #expect(ColorValidator.normalizedHex(input) == nil, "\(input) was accepted")
        }
        #expect(throws: ClipDraftError.invalidColor) { try ClipDraft.color("#12") }
    }

    @Test("A color clip is updated in place and the edit can be undone")
    func updateAndUndoColor() throws {
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, mediaDirectory: FileManager.default.temporaryDirectory)
        let item = try store.insertOrBump(try ClipDraft.color("#88C0D0").makeItem())
        #expect(item.kind == .color)
        let previous = try #require(try store.getClip(id: item.id))

        let draft = try ClipDraft.color("abc")
        try store.updateClipContent(clipID: item.id, draft: draft)
        undo.record(.editContent(previous: previous))
        let edited = try #require(try store.getClip(id: item.id))
        #expect(edited.kind == .color)
        #expect(edited.textContent == "#AABBCC")
        #expect(edited.colorHex == "#AABBCC")
        #expect(edited.contentHash == ClipDraft.contentHash(forText: "#AABBCC"))

        let entry = try #require(undo.pop())
        guard case .editContent(let saved) = entry else { Issue.record("unexpected entry"); return }
        try store.restoreClipContent(saved)
        let restored = try #require(try store.getClip(id: item.id))
        #expect(restored.colorHex == "#88C0D0")
        #expect(restored.textContent == "#88C0D0")
    }
}
