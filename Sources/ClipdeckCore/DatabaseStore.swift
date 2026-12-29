import CryptoKit
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        }
    }
}

public enum ClipEditError: Error, LocalizedError, Equatable {
    case duplicateContent

    public var errorDescription: String? {
        switch self {
        case .duplicateContent: return "The same content is already saved as another clip."
        }
    }
}

public final class DatabaseStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String
    /// False only for a read-only open of a database the app has not migrated yet.
    private var hasLabelColumns = true
    /// Set when the label columns could not be added or backed up; the app keeps running without labels.
    public private(set) var labelMigrationWarning: String?
    /// False for a read-only open of an older database, or when the rich text migration was skipped.
    private var hasRichTextColumns = true
    /// Set when the rich text columns could not be added or backed up; clips then keep plain text only.
    public private(set) var richTextMigrationWarning: String?
    public static let richTextMigratedKey = "rich_text_migrated"
    /// False for a read-only open of an older database, or when the pinboard order migration was skipped.
    private var hasPinboardPosition = true
    /// Set when `pinboard_items.position` could not be added or backed up; pinboards then keep recency order.
    public private(set) var pinboardOrderMigrationWarning: String?
    public static let pinboardOrderMigratedKey = "pinboard_order_migrated"

    public init(path: String = ClipdeckPaths.databaseURL.path, readOnly: Bool = false) throws {
        self.path = path
        if path != ":memory:" && !readOnly {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)

        var handle: OpaquePointer?
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(msg)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)

        if !readOnly {
            try migrate()
        }
        hasLabelColumns = columnExists("clips", "custom_title") && columnExists("clips", "keywords_json")
        hasRichTextColumns = richTextColumnsExist
        hasPinboardPosition = columnExists("pinboard_items", "position")
    }

    /// Columns read by `readClipRow`, in index order.
    private var clipColumnsSQL: String {
        """
        clips.id, clips.kind, clips.content_hash, clips.text_content, clips.title, clips.subtitle, \
        clips.url_host, clips.code_language, clips.color_hex, clips.image_path, clips.thumbnail_path, \
        clips.file_paths_json, clips.ocr_text, clips.source_app_name, clips.source_bundle_id, \
        clips.byte_size, clips.created_at, clips.updated_at, clips.use_count, \
        \(hasLabelColumns ? "clips.custom_title, clips.keywords_json" : "NULL, '[]'"), \
        \(hasRichTextColumns ? "clips.rtf_data, clips.html_data" : "NULL, NULL")
        """
    }

    private var richTextColumnsExist: Bool {
        columnExists("clips", "rtf_data") && columnExists("clips", "html_data")
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        lock.unlock()
    }

    private func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "exec error"
            sqlite3_free(errMsg)
            throw DatabaseError.stepFailed(msg)
        }
    }

    private func migrate() throws {
        try execute("""
        PRAGMA journal_mode = WAL;
        PRAGMA foreign_keys = ON;
        PRAGMA synchronous = NORMAL;

        CREATE TABLE IF NOT EXISTS clips (
            rowid INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            text_content TEXT NOT NULL,
            title TEXT NOT NULL,
            subtitle TEXT NOT NULL DEFAULT '',
            url_host TEXT,
            code_language TEXT,
            color_hex TEXT,
            image_path TEXT,
            thumbnail_path TEXT,
            file_paths_json TEXT NOT NULL DEFAULT '[]',
            ocr_text TEXT,
            source_app_name TEXT,
            source_bundle_id TEXT,
            byte_size INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            use_count INTEGER NOT NULL DEFAULT 1
        );

        CREATE INDEX IF NOT EXISTS idx_clips_updated_at ON clips(updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_kind ON clips(kind);

        CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(
            text_content,
            title,
            subtitle,
            url_host,
            source_app_name,
            ocr_text,
            content='clips',
            content_rowid='rowid',
            tokenize='unicode61'
        );

        CREATE TRIGGER IF NOT EXISTS clips_ai AFTER INSERT ON clips BEGIN
            INSERT INTO clips_fts(rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES (new.rowid, new.text_content, new.title, new.subtitle, coalesce(new.url_host, ''), coalesce(new.source_app_name, ''), coalesce(new.ocr_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS clips_ad AFTER DELETE ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES ('delete', old.rowid, old.text_content, old.title, old.subtitle, coalesce(old.url_host, ''), coalesce(old.source_app_name, ''), coalesce(old.ocr_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS clips_au AFTER UPDATE ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES ('delete', old.rowid, old.text_content, old.title, old.subtitle, coalesce(old.url_host, ''), coalesce(old.source_app_name, ''), coalesce(old.ocr_text, ''));
            INSERT INTO clips_fts(rowid, text_content, title, subtitle, url_host, source_app_name, ocr_text)
            VALUES (new.rowid, new.text_content, new.title, new.subtitle, coalesce(new.url_host, ''), coalesce(new.source_app_name, ''), coalesce(new.ocr_text, ''));
        END;

        CREATE TABLE IF NOT EXISTS pinboards (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL UNIQUE,
            color_hex TEXT NOT NULL DEFAULT '#88C0D0',
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS pinboard_items (
            pinboard_id TEXT NOT NULL,
            clip_id TEXT NOT NULL,
            pinned_at REAL NOT NULL,
            PRIMARY KEY (pinboard_id, clip_id),
            FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE,
            FOREIGN KEY (clip_id) REFERENCES clips(id) ON DELETE CASCADE
        );
        """)
        // Must run before separatePinboardCopies, whose copyClip reads these columns.
        // A failure here disables titles and keywords instead of stopping the app from opening.
        do {
            if !(columnExists("clips", "custom_title") && columnExists("clips", "keywords_json")) {
                try backupBeforeMigration(suffix: "labels")
            }
            try addLabelColumns()
        } catch {
            labelMigrationWarning = "Titles and keywords are unavailable: " + error.localizedDescription
            NSLog("Clipdeck label migration failed: %@", error.localizedDescription)
        }
        hasLabelColumns = columnExists("clips", "custom_title") && columnExists("clips", "keywords_json")
        // Same failure handling as labels: without a backup the columns are not added and clips stay plain text.
        do {
            try migrateRichTextColumns()
        } catch {
            richTextMigrationWarning = "Rich text formatting is unavailable: " + error.localizedDescription
            NSLog("Clipdeck rich text migration failed: %@", error.localizedDescription)
        }
        hasRichTextColumns = richTextColumnsExist
        try separatePinboardCopies()
        // Same failure handling again: without a backup the column is not added and pinboards keep recency order.
        do {
            try migratePinboardOrder()
        try migrateLockedPinboards()
        } catch {
            pinboardOrderMigrationWarning = "Pinboard ordering is unavailable: " + error.localizedDescription
            NSLog("Clipdeck pinboard order migration failed: %@", error.localizedDescription)
        }
        hasPinboardPosition = columnExists("pinboard_items", "position")
    }

    /// Adds `pinboard_items.position` and numbers each pinboard's items in the order they were shown
    /// (most recently updated first), all in one transaction.
    private func migratePinboardOrder() throws {
        let hasColumn = columnExists("pinboard_items", "position")
        if hasColumn, try metaValue(Self.pinboardOrderMigratedKey) == "1" { return }
        if !hasColumn { try backupBeforeMigration(suffix: "pinboard-order") }
        try execute("BEGIN IMMEDIATE;")
        do {
            if !hasColumn {
                try execute("ALTER TABLE pinboard_items ADD COLUMN position INTEGER NOT NULL DEFAULT 0;")
            }
            try execute("""
            UPDATE pinboard_items SET position = (
                SELECT COUNT(*) FROM pinboard_items p2
                JOIN clips c2 ON c2.id = p2.clip_id
                JOIN clips c1 ON c1.id = pinboard_items.clip_id
                WHERE p2.pinboard_id = pinboard_items.pinboard_id
                  AND (c2.updated_at > c1.updated_at OR (c2.updated_at = c1.updated_at AND c2.rowid > c1.rowid))
            );
            """)
            try setMetaValue(Self.pinboardOrderMigratedKey, "1")
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func migrateRichTextColumns() throws {
        if !richTextColumnsExist {
            try backupBeforeMigration(suffix: "rich-text")
            if !columnExists("clips", "rtf_data") {
                try execute("ALTER TABLE clips ADD COLUMN rtf_data BLOB;")
            }
            if !columnExists("clips", "html_data") {
                try execute("ALTER TABLE clips ADD COLUMN html_data TEXT;")
            }
        }
        if try metaValue(Self.richTextMigratedKey) != "1" {
            try setMetaValue(Self.richTextMigratedKey, "1")
        }
    }

    /// Copies the database (including its WAL) next to itself as `<path>.before-<suffix>.bak` before a
    /// schema change. Skipped for new, empty or in-memory databases.
    private func backupBeforeMigration(suffix: String) throws {
        guard path != ":memory:",
              (try? scalarText("SELECT COUNT(*) FROM clips;", [])) != "0" else { return }
        // One fixed name: an existing backup is from the first attempt and is kept as is.
        let destination = path + ".before-\(suffix).bak"
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return }
            throw DatabaseError.openFailed("backup path is a directory")
        }
        var target: OpaquePointer?
        guard sqlite3_open_v2(destination, &target, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            let message = target.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(target)
            throw DatabaseError.openFailed("backup: " + message)
        }
        defer { sqlite3_close(target) }
        guard let backup = sqlite3_backup_init(target, "main", db, "main") else {
            throw DatabaseError.stepFailed("backup: " + (target.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"))
        }
        let rc = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard rc == SQLITE_DONE else { throw DatabaseError.stepFailed("backup failed (\(rc))") }
    }

    private func addLabelColumns() throws {
        if !columnExists("clips", "custom_title") {
            try execute("ALTER TABLE clips ADD COLUMN custom_title TEXT;")
        }
        if !columnExists("clips", "keywords_json") {
            try execute("ALTER TABLE clips ADD COLUMN keywords_json TEXT NOT NULL DEFAULT '[]';")
        }
    }

    private func columnExists(_ table: String, _ column: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(" + table + ");", -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1), String(cString: name) == column { return true }
        }
        return false
    }

    /// Pinboard (group) items are independent copies (`in_history = 0`). Older databases linked the
    /// history row itself, so give every such link its own copy. Existing rows and files are kept.
    private func separatePinboardCopies() throws {
        if !columnExists("clips", "in_history") {
            try execute("ALTER TABLE clips ADD COLUMN in_history INTEGER NOT NULL DEFAULT 1;")
        }
        var links: [(pinboard: String, clip: String)] = []
        var stmt: OpaquePointer?
        let sql = "SELECT pi.pinboard_id, pi.clip_id FROM pinboard_items pi JOIN clips c ON c.id = pi.clip_id WHERE c.in_history = 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            links.append((String(cString: sqlite3_column_text(stmt, 0)), String(cString: sqlite3_column_text(stmt, 1))))
        }
        sqlite3_finalize(stmt)
        guard !links.isEmpty else { return }
        try execute("BEGIN IMMEDIATE;")
        do {
            for link in links {
                let copyID = try copyClip(id: link.clip)
                try run("UPDATE pinboard_items SET clip_id = ? WHERE pinboard_id = ? AND clip_id = ?;", [copyID, link.pinboard, link.clip])
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Runs a statement with text bindings. Caller holds the lock.
    private func run(_ sql: String, _ values: [String]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() { sqlite3_bind_text(stmt, Int32(index + 1), value, -1, SQLITE_TRANSIENT) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.stepFailed(lastErrorMessage()) }
    }

    private func scalarText(_ sql: String, _ values: [String]) throws -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() { sqlite3_bind_text(stmt, Int32(index + 1), value, -1, SQLITE_TRANSIENT) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }

    /// Inserts an independent pinboard copy of a clip. Media paths are shared; a file is only deleted once no clip uses it.
    private func copyClip(id: String) throws -> String {
        let newID = UUID().uuidString
        var optionalColumns = hasLabelColumns ? ", custom_title, keywords_json" : ""
        if hasRichTextColumns { optionalColumns += ", rtf_data, html_data" }
        try run("""
        INSERT INTO clips (id, kind, content_hash, text_content, title, subtitle, url_host, code_language, color_hex,
            image_path, thumbnail_path, file_paths_json, ocr_text, source_app_name, source_bundle_id, byte_size, created_at, updated_at, use_count, in_history\(optionalColumns))
        SELECT ?, kind, content_hash || '\(Self.pinboardHashMarker)' || ?, text_content, title, subtitle, url_host, code_language, color_hex,
            image_path, thumbnail_path, file_paths_json, ocr_text, source_app_name, source_bundle_id, byte_size, created_at, updated_at, use_count, 0\(optionalColumns)
        FROM clips WHERE id = ?;
        """, [newID, newID, id])
        return newID
    }

    private static let pinboardHashMarker = ":pinboard:"
    private static let pinboardHashMarkerEnd = ":pinboard;"

    /// Pinboard copies keep a per-copy hash so they never collide with history. Idempotent, because
    /// undo passes back a hash that already carries the suffix.
    private static func pinboardCopyHash(_ hash: String, copyID: String) -> String {
        let suffix = pinboardHashMarker + copyID
        return hash.hasSuffix(suffix) ? hash : hash + suffix
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    @discardableResult
    public func insertOrBump(_ item: ClipItem) throws -> ClipItem {
        lock.lock()
        defer { lock.unlock() }

        if let existing = try fetchClipByHash(item.contentHash) {
            let now = Date().timeIntervalSince1970
            // The hash covers plain text only, so the latest copy's formatting replaces the stored pair;
            // a plain-only copy of the same text keeps the formatting already stored.
            let replacesRichText = hasRichTextColumns && item.hasRichFormatting
            let richAssignments = replacesRichText ? ", rtf_data = ?, html_data = ?" : ""
            let sql = "UPDATE clips SET updated_at = ?, use_count = use_count + 1, source_app_name = coalesce(?, source_app_name), source_bundle_id = coalesce(?, source_bundle_id)\(richAssignments) WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now)
            bindOptionalText(stmt, 2, item.sourceAppName)
            bindOptionalText(stmt, 3, item.sourceBundleID)
            var next: Int32 = 4
            if replacesRichText {
                bindOptionalBlob(stmt, next, item.rtfData)
                bindOptionalText(stmt, next + 1, item.htmlData)
                next += 2
            }
            sqlite3_bind_text(stmt, next, existing.id, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
            return (try getClip(id: existing.id)) ?? existing
        }

        try insertClipRow(item, inHistory: true)
        return item
    }

    /// Replaces a clip's content in place (#34, #37). Dates, use count, labels and pinboards are kept, so
    /// undo can write the previous values back. The clips_au trigger keeps the search index in sync.
    /// Throws `ClipRestoreError.clipMissing` when the clip is gone and `ClipEditError.duplicateContent`
    /// when another clip already holds the same content; the database is unchanged in both cases.
    public func updateClipContent(
        clipID: String,
        kind: ClipKind,
        textContent: String,
        title: String,
        contentHash: String,
        rtfData: Data?,
        htmlData: String?,
        colorHex: String?,
        subtitle: String = "",
        urlHost: String? = nil,
        codeLanguage: String? = nil
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            guard let inHistory = try scalarText("SELECT in_history FROM clips WHERE id = ?;", [clipID]) else {
                throw ClipRestoreError.clipMissing
            }
            let storedHash = inHistory == "0" ? Self.pinboardCopyHash(contentHash, copyID: clipID) : contentHash
            if try scalarText("SELECT COUNT(*) FROM clips WHERE content_hash = ? AND id <> ?;", [storedHash, clipID]) != "0" {
                throw ClipEditError.duplicateContent
            }
            var assignments = "kind = ?, text_content = ?, title = ?, subtitle = ?, url_host = ?, code_language = ?, color_hex = ?, content_hash = ?, byte_size = ?"
            if hasRichTextColumns { assignments += ", rtf_data = ?, html_data = ?" }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE clips SET \(assignments) WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            sqlite3_bind_text(stmt, 1, kind.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, textContent, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, title, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, subtitle, -1, SQLITE_TRANSIENT)
            bindOptionalText(stmt, 5, urlHost)
            bindOptionalText(stmt, 6, codeLanguage)
            bindOptionalText(stmt, 7, colorHex)
            sqlite3_bind_text(stmt, 8, storedHash, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 9, Int64(textContent.utf8.count))
            var next: Int32 = 10
            if hasRichTextColumns {
                bindOptionalBlob(stmt, next, rtfData)
                bindOptionalText(stmt, next + 1, htmlData)
                next += 2
            }
            sqlite3_bind_text(stmt, next, clipID, -1, SQLITE_TRANSIENT)
            let rc = sqlite3_step(stmt)
            let failure = rc == SQLITE_DONE ? nil : lastErrorMessage()
            let changed = sqlite3_changes(db) > 0
            sqlite3_finalize(stmt)
            if let failure { throw DatabaseError.stepFailed(failure) }
            guard changed else { throw ClipRestoreError.clipMissing }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Writes a clip's content as it was before `updateClipContent`, for undo.
    public func restoreClipContent(_ previous: ClipItem) throws {
        try updateClipContent(
            clipID: previous.id,
            kind: previous.kind,
            textContent: previous.textContent,
            title: previous.title,
            contentHash: previous.contentHash,
            rtfData: previous.rtfData,
            htmlData: previous.htmlData,
            colorHex: previous.colorHex,
            subtitle: previous.subtitle,
            urlHost: previous.urlHost,
            codeLanguage: previous.codeLanguage
        )
    }

    public func updateOCRText(clipID: String, text: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = "UPDATE clips SET ocr_text = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, text, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, clipID, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Sets or clears the clip's custom title and keywords. Leaves updated_at alone so history order does not change.
    public func setLabels(clipID: String, customTitle: String?, keywords: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard hasLabelColumns else {
            throw DatabaseError.stepFailed(labelMigrationWarning ?? "Titles and keywords are unavailable for this database.")
        }
        let sql = "UPDATE clips SET custom_title = ?, keywords_json = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, 1, ClipLabels.normalizedTitle(customTitle))
        sqlite3_bind_text(stmt, 2, Self.keywordsJSON(ClipLabels.normalize(keywords)), -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, clipID, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    private static func keywordsJSON(_ keywords: [String]) -> String {
        let encoder = JSONEncoder()
        // Stores "a/b" as typed rather than "a\/b".
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return (try? String(data: encoder.encode(keywords), encoding: .utf8)) ?? "[]"
    }

    public func getClip(id: String) throws -> ClipItem? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT \(clipColumnsSQL) FROM clips WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            var item = readClipRow(stmt)
            item.pinboardIDs = (try? pinboardIDs(forClip: item.id)) ?? []
            return item
        }
        return nil
    }

    private func fetchClipByHash(_ hash: String) throws -> ClipItem? {
        let sql = "SELECT \(clipColumnsSQL) FROM clips WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, hash, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            var item = readClipRow(stmt)
            item.pinboardIDs = (try? pinboardIDs(forClip: item.id)) ?? []
            return item
        }
        return nil
    }

    public func fetchClips(query: ClipQuery = ClipQuery()) throws -> [ClipItem] {
        lock.lock()
        defer { lock.unlock() }

        let limit = max(1, query.limit)
        // A global search also reads pinboard copies; fetch extra rows so merging copies still fills the limit.
        var fetchQuery = query
        if query.isGlobalSearch { fetchQuery.limit = limit * 2 }

        let trimmedSearch = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [ClipItem]
        if trimmedSearch.isEmpty {
            results = try executeFetch(query: fetchQuery, ftsMatch: nil, likePattern: nil)
        } else {
            let pattern = "%\(trimmedSearch)%"
            var contentResults: [ClipItem] = []
            if let ftsQuery = buildFTSQuery(trimmedSearch) {
                contentResults = try executeFetch(query: fetchQuery, ftsMatch: ftsQuery, likePattern: nil)
            }
            if contentResults.isEmpty {
                contentResults = try executeFetch(query: fetchQuery, ftsMatch: nil, likePattern: pattern)
            }
            results = contentResults
            if hasLabelColumns {
                // FTS does not index labels, and SQLite LIKE folds case only for ASCII and would also match the
                // stored JSON's punctuation. Labeled clips are few, so match all of them here in Swift instead.
                let labelResults = try executeFetch(query: fetchQuery, ftsMatch: nil, likePattern: nil, labeledOnly: true)
                    .filter { ClipLabels.matchesLabels($0, query: trimmedSearch) }
                let labelIDs = Set(labelResults.map(\.id))
                results = labelResults + contentResults.filter { !labelIDs.contains($0.id) }
            }
        }
        guard query.isGlobalSearch else { return Array(results.prefix(limit)) }
        var merged = Array(Self.mergingCopies(results).prefix(limit))
        for index in merged.indices {
            merged[index].pinboardIDs = try pinboardsHoldingContent(of: merged[index])
        }
        return merged
    }

    /// Every pinboard holding a copy of the clip's content, in the order the copies were pinned. Caller holds the lock.
    private func pinboardsHoldingContent(of item: ClipItem) throws -> [String] {
        let base = Self.baseContentHash(item.contentHash)
        // A range on the indexed hash column finds every "<base>:pinboard:<copy id>".
        let boards = try orderedIDs("""
        SELECT pi.pinboard_id FROM pinboard_items pi JOIN clips c ON c.id = pi.clip_id
        WHERE c.id = ?1 OR (c.content_hash > ?2 AND c.content_hash < ?3) ORDER BY pi.pinned_at;
        """, [item.id, base + Self.pinboardHashMarker, base + Self.pinboardHashMarkerEnd])
        var unique: [String] = []
        for board in boards where !unique.contains(board) { unique.append(board) }
        return unique
    }

    /// The content hash shared by a history clip and its pinboard copies.
    static func baseContentHash(_ hash: String) -> String {
        guard let marker = hash.range(of: pinboardHashMarker) else { return hash }
        return String(hash[..<marker.lowerBound])
    }

    /// Collapses copies of the same content into one result at the position of the first copy.
    /// A pinboard copy is preferred, since labels are kept per copy, and it lists every matching copy's pinboards.
    static func mergingCopies(_ items: [ClipItem]) -> [ClipItem] {
        var order: [String] = []
        var groups: [String: [ClipItem]] = [:]
        for item in items {
            let key = baseContentHash(item.contentHash)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.compactMap { key in
            guard let copies = groups[key], var chosen = copies.first(where: { !$0.pinboardIDs.isEmpty }) ?? copies.first else { return nil }
            var boards = chosen.pinboardIDs
            for copy in copies {
                for board in copy.pinboardIDs where !boards.contains(board) { boards.append(board) }
            }
            chosen.pinboardIDs = boards
            return chosen
        }
    }

    /// `labeledOnly` returns every clip with a custom title or keywords that passes the query's filters, ignoring its limit.
    private func executeFetch(query: ClipQuery, ftsMatch: String?, likePattern: String?, labeledOnly: Bool = false) throws -> [ClipItem] {
        var joins: [String] = []
        var clauses: [String] = []
        var bindings: [String] = []

        if let ftsMatch {
            joins.append("JOIN clips_fts ON clips_fts.rowid = clips.rowid")
            clauses.append("clips_fts MATCH ?")
            bindings.append(ftsMatch)
        } else if let likePattern {
            var columns = "clips.text_content LIKE ? OR clips.title LIKE ? OR clips.subtitle LIKE ? OR coalesce(clips.url_host, '') LIKE ? OR coalesce(clips.color_hex, '') LIKE ? OR coalesce(clips.ocr_text, '') LIKE ? OR coalesce(clips.source_app_name, '') LIKE ?"
            var count = 7
            if hasLabelColumns {
                // Keywords are matched by the label pass in fetchClips, not by LIKE on their JSON.
                columns += " OR coalesce(clips.custom_title, '') LIKE ?"
                count += 1
            }
            clauses.append("(\(columns))")
            for _ in 0..<count { bindings.append(likePattern) }
        } else if labeledOnly {
            clauses.append("(clips.custom_title IS NOT NULL OR clips.keywords_json <> '[]')")
        }

        let lockedIDs = (try? lockedPinboardIDs()) ?? []
        let hiddenLocked = lockedIDs.subtracting(query.unlockedPinboardIDs)
        if let pinboardID = query.pinboardID, hiddenLocked.contains(pinboardID) {
            return []
        }
        if !hiddenLocked.isEmpty {
            let lockedPlaceholders = Self.placeholders(hiddenLocked.count)
            clauses.append("NOT EXISTS (SELECT 1 FROM pinboard_items lpi WHERE lpi.clip_id = clips.id AND lpi.pinboard_id IN (\(lockedPlaceholders)))")
            bindings.append(contentsOf: hiddenLocked.sorted())
        }
        if let pinboardID = query.pinboardID {
            joins.append("JOIN pinboard_items cp ON cp.clip_id = clips.id")
            clauses.append("cp.pinboard_id = ?")
            bindings.append(pinboardID)
        } else if !query.isGlobalSearch {
            // Browsing All and the type tabs never shows the independent copies stored in pinboards.
            clauses.append("clips.in_history = 1")
        }

        let kinds = query.effectiveKinds.map(\.rawValue).sorted()
        if !kinds.isEmpty {
            clauses.append("clips.kind IN (\(Self.placeholders(kinds.count)))")
            bindings.append(contentsOf: kinds)
        }

        let apps = query.sourceAppBundleIDs.sorted()
        if !apps.isEmpty {
            clauses.append("clips.source_bundle_id IN (\(Self.placeholders(apps.count)))")
            bindings.append(contentsOf: apps)
        }

        if let dateRange = query.dateRange {
            // A literal, because bindings are text and updated_at is compared as a number.
            clauses.append("clips.updated_at >= \(dateRange.cutoffDate().timeIntervalSince1970)")
        }

        let boards = query.filterPinboardIDs.sorted()
        if !boards.isEmpty {
            clauses.append("clips.id IN (SELECT clip_id FROM pinboard_items WHERE pinboard_id IN (\(Self.placeholders(boards.count))))")
            bindings.append(contentsOf: boards)
        }

        if query.gifOnly {
            clauses.append("clips.kind = 'image' AND lower(coalesce(clips.image_path, '')) LIKE '%.gif'")
        }

        var sql = "SELECT \(clipColumnsSQL) FROM clips"
        if !joins.isEmpty { sql += " " + joins.joined(separator: " ") }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        if query.pinboardID != nil && hasPinboardPosition {
            sql += " ORDER BY cp.position ASC, clips.created_at DESC LIMIT ?;"
        } else {
            sql += " ORDER BY clips.updated_at DESC LIMIT ?;"
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindings.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), val, -1, SQLITE_TRANSIENT)
        }
        // LIMIT -1 means no limit in SQLite.
        sqlite3_bind_int(stmt, Int32(bindings.count + 1), labeledOnly ? -1 : Int32(max(1, query.limit)))

        var items: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            items.append(readClipRow(stmt))
        }

        if !items.isEmpty {
            let map = (try? pinboardMap(forClipIDs: items.map(\.id))) ?? [:]
            for idx in items.indices {
                items[idx].pinboardIDs = map[items[idx].id] ?? []
            }
        }
        return items
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    /// Apps that clips were copied from, most recently used first, for the search filter menu.
    public func distinctSourceApps() throws -> [(bundleID: String, name: String)] {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        SELECT source_bundle_id, coalesce(max(source_app_name), source_bundle_id) FROM clips
        WHERE coalesce(source_bundle_id, '') <> ''
        GROUP BY source_bundle_id ORDER BY max(updated_at) DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        defer { sqlite3_finalize(stmt) }
        var apps: [(bundleID: String, name: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let bundleID = columnText(stmt, 0) else { continue }
            apps.append((bundleID, columnText(stmt, 1) ?? bundleID))
        }
        return apps
    }

    /// Where a clip is listed when nothing is searched or filtered: its pinboard (nil for history) and its
    /// 0-based index there, counting every item rather than only the first page. A pinboard copy is looked
    /// up in `pinboardID` when given, else in the first pinboard that holds it. Nil when the clip is gone.
    public func locateClip(id: String, inPinboard pinboardID: String?) throws -> (pinboardID: String?, position: Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard let inHistory = try scalarText("SELECT in_history FROM clips WHERE id = ?;", [id]) else { return nil }
        if inHistory == "1" {
            let ids = try orderedIDs("SELECT id FROM clips WHERE in_history = 1 ORDER BY updated_at DESC;", [])
            return ids.firstIndex(of: id).map { (nil, $0) }
        }
        let boards = try orderedIDs("SELECT pinboard_id FROM pinboard_items WHERE clip_id = ? ORDER BY pinned_at DESC;", [id])
        guard let board = pinboardID.flatMap({ boards.contains($0) ? $0 : nil }) ?? boards.first else { return nil }
        let order = hasPinboardPosition
            ? try pinboardOrder(board)
            : try orderedIDs("SELECT cp.clip_id FROM pinboard_items cp JOIN clips ON clips.id = cp.clip_id WHERE cp.pinboard_id = ? ORDER BY clips.updated_at DESC;", [board])
        return order.firstIndex(of: id).map { (board, $0) }
    }

    /// The first column of every row, in order. Caller holds the lock.
    private func orderedIDs(_ sql: String, _ values: [String]) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() { sqlite3_bind_text(stmt, Int32(index + 1), value, -1, SQLITE_TRANSIENT) }
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = columnText(stmt, 0) { ids.append(id) }
        }
        return ids
    }

    private func buildFTSQuery(_ raw: String) -> String? {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    public func deleteClip(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = "DELETE FROM clips WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func clearUnpinned() throws {
        try execute("DELETE FROM clips WHERE in_history = 1;")
    }

    /// Prunes unpinned clips beyond limit (most recent kept). Pinned clips are NEVER removed.
    public func pruneToLimit(_ limit: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        DELETE FROM clips
        WHERE in_history = 1
          AND id NOT IN (
              SELECT id FROM clips
              WHERE in_history = 1
              ORDER BY updated_at DESC
              LIMIT ?
          );
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(0, limit)))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func totalClipCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM clips WHERE in_history = 1;", -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    // MARK: - Restore and media cleanup

    /// Media paths kept on disk while an undo entry can still restore a clip that uses them.
    private var retainedMedia: [String: Int] = [:]

    public func retainMedia(_ paths: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for path in paths { retainedMedia[path, default: 0] += 1 }
    }

    public func releaseMedia(_ paths: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for path in paths {
            guard let count = retainedMedia[path] else { continue }
            retainedMedia[path] = count > 1 ? count - 1 : nil
        }
    }

    public func mediaRetainCount(_ path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return retainedMedia[path] ?? 0
    }

    /// True when any clip, in history or a pinboard, uses the file as its image or thumbnail.
    public func isMediaPathReferenced(_ path: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return try scalarText("SELECT COUNT(*) FROM clips WHERE image_path = ? OR thumbnail_path = ?;", [path, path]) != "0"
    }

    /// Deletes a media file once no clip and no pending undo entry uses it.
    /// Only files inside `mediaDirectory` are removed; returns true when the file was deleted.
    @discardableResult
    public func removeMediaIfUnreferenced(_ path: String?, mediaDirectory: URL = ClipdeckPaths.mediaDirectory) -> Bool {
        guard let path, !path.isEmpty, Self.isFile(path, inside: mediaDirectory) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard retainedMedia[path] == nil, (try? isMediaPathReferenced(path)) == false else { return false }
        return (try? FileManager.default.removeItem(atPath: path)) != nil
    }

    static func isFile(_ path: String, inside directory: URL) -> Bool {
        let dir = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return file.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/")
    }

    /// Re-inserts a deleted clip with its original id, dates, labels and media paths, and puts it back
    /// in its pinboards. Runs in one transaction; nothing changes when it throws.
    public func restoreClip(_ item: ClipItem, pinboardIDs: [String]) throws {
        try restoreClips([DeletedClipSnapshot(item: item, pinboardIDs: pinboardIDs)])
    }

    public func restoreClips(_ snapshots: [DeletedClipSnapshot]) throws {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            // Each pinboard item goes to the front, so insert the last snapshot first to keep their order.
            for snapshot in snapshots.reversed() {
                if try scalarText("SELECT COUNT(*) FROM clips WHERE id = ? OR content_hash = ?;", [snapshot.item.id, snapshot.item.contentHash]) != "0" {
                    throw ClipRestoreError.clipExists
                }
                for boardID in snapshot.pinboardIDs {
                    if try scalarText("SELECT COUNT(*) FROM pinboards WHERE id = ?;", [boardID]) == "0" {
                        throw ClipRestoreError.pinboardMissing
                    }
                }
                // Pinboard items are independent copies outside history; see separatePinboardCopies.
                try insertClipRow(snapshot.item, inHistory: snapshot.pinboardIDs.isEmpty)
                for boardID in snapshot.pinboardIDs {
                    try insertPinboardItem(pinboardID: boardID, clipID: snapshot.item.id, pinnedAt: Date())
                }
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Inserts a complete clip row. Returns false when `ignoreConflicts` skipped an existing id or content hash.
    /// Caller holds the lock. The clips_ai trigger keeps the search index in sync.
    @discardableResult
    private func insertClipRow(_ item: ClipItem, inHistory: Bool, ignoreConflicts: Bool = false) throws -> Bool {
        var optionalColumns = hasLabelColumns ? ", custom_title, keywords_json" : ""
        var optionalValues = hasLabelColumns ? ", ?, ?" : ""
        if hasRichTextColumns {
            optionalColumns += ", rtf_data, html_data"
            optionalValues += ", ?, ?"
        }
        let sql = """
        INSERT \(ignoreConflicts ? "OR IGNORE " : "")INTO clips (id, kind, content_hash, text_content, title, subtitle, url_host, code_language, color_hex,
            image_path, thumbnail_path, file_paths_json, ocr_text, source_app_name, source_bundle_id, byte_size, created_at, updated_at, use_count, in_history\(optionalColumns))
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?\(optionalValues));
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        let filesJSON = (try? String(data: JSONEncoder().encode(item.filePaths), encoding: .utf8)) ?? "[]"
        sqlite3_bind_text(stmt, 1, item.id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, item.kind.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, item.contentHash, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, item.textContent, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, item.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 6, item.subtitle, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, 7, item.urlHost)
        bindOptionalText(stmt, 8, item.codeLanguage)
        bindOptionalText(stmt, 9, item.colorHex)
        bindOptionalText(stmt, 10, item.imagePath)
        bindOptionalText(stmt, 11, item.thumbnailPath)
        sqlite3_bind_text(stmt, 12, filesJSON, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, 13, item.ocrText)
        bindOptionalText(stmt, 14, item.sourceAppName)
        bindOptionalText(stmt, 15, item.sourceBundleID)
        sqlite3_bind_int64(stmt, 16, Int64(item.byteSize))
        sqlite3_bind_double(stmt, 17, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 18, item.updatedAt.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 19, Int64(item.useCount))
        sqlite3_bind_int(stmt, 20, inHistory ? 1 : 0)
        var next: Int32 = 21
        if hasLabelColumns {
            bindOptionalText(stmt, next, ClipLabels.normalizedTitle(item.customTitle))
            sqlite3_bind_text(stmt, next + 1, Self.keywordsJSON(ClipLabels.normalize(item.keywords)), -1, SQLITE_TRANSIENT)
            next += 2
        }
        if hasRichTextColumns {
            bindOptionalBlob(stmt, next, item.rtfData)
            bindOptionalText(stmt, next + 1, item.htmlData)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return sqlite3_changes(db) > 0
    }

    /// Links a clip to a pinboard as its first item. Caller holds the lock.
    private func insertPinboardItem(pinboardID: String, clipID: String, pinnedAt: Date, ignoreConflicts: Bool = false) throws {
        let position = hasPinboardPosition ? ", position" : ""
        let positionValue = hasPinboardPosition ? ", (SELECT coalesce(MIN(position), 0) - 1 FROM pinboard_items WHERE pinboard_id = ?1)" : ""
        let sql = "INSERT \(ignoreConflicts ? "OR IGNORE " : "")INTO pinboard_items (pinboard_id, clip_id, pinned_at\(position)) VALUES (?1, ?2, ?3\(positionValue));"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pinboardID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, clipID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, pinnedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    // MARK: - Retention

    /// Number of unpinned history clips that `prune` would delete now.
    public func countEligibleForPruning(policy: RetentionPolicy, countLimit: Int, now: Date = Date()) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try pruneCandidates(policy: policy, countLimit: countLimit, now: now).count
    }

    /// Deletes unpinned history clips outside the retention policy and then their media files that no
    /// other clip or pending undo uses. Pinboard items are never touched. Returns the number of clips deleted.
    @discardableResult
    public func prune(policy: RetentionPolicy, countLimit: Int, now: Date = Date(), mediaDirectory: URL = ClipdeckPaths.mediaDirectory) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let candidates = try pruneCandidates(policy: policy, countLimit: countLimit, now: now)
        guard !candidates.isEmpty else { return 0 }
        try execute("BEGIN IMMEDIATE;")
        do {
            for candidate in candidates { try run("DELETE FROM clips WHERE id = ?;", [candidate.id]) }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
        for path in Set(candidates.flatMap { $0.mediaPaths }) {
            removeMediaIfUnreferenced(path, mediaDirectory: mediaDirectory)
        }
        return candidates.count
    }

    /// Caller holds the lock. A clip exactly at the age limit is kept.
    private func pruneCandidates(policy: RetentionPolicy, countLimit: Int, now: Date) throws -> [(id: String, mediaPaths: [String])] {
        let sql: String
        var stmt: OpaquePointer?
        switch policy {
        case .forever:
            return []
        case .countLimit:
            sql = """
            SELECT id, image_path, thumbnail_path FROM clips
            WHERE in_history = 1
              AND id NOT IN (SELECT id FROM clips WHERE in_history = 1 ORDER BY updated_at DESC LIMIT ?);
            """
        case .oneDay, .oneWeek, .oneMonth, .oneYear:
            sql = "SELECT id, image_path, thumbnail_path FROM clips WHERE in_history = 1 AND updated_at < ?;"
        }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        if let maxAge = policy.timeInterval {
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - maxAge)
        } else {
            sqlite3_bind_int(stmt, 1, Int32(max(0, countLimit)))
        }
        var rows: [(id: String, mediaPaths: [String])] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, 0) else { continue }
            rows.append((id, [columnText(stmt, 1), columnText(stmt, 2)].compactMap { $0 }))
        }
        return rows
    }

    // MARK: - Backup support

    /// Copies the whole database into a new SQLite file with the online backup API, which reads a
    /// consistent snapshot while the app keeps running. The copy uses a rollback journal, not WAL.
    public func writeSnapshot(to url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        var target: OpaquePointer?
        guard sqlite3_open_v2(url.path, &target, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            let message = target.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(target)
            throw DatabaseError.openFailed("snapshot: " + message)
        }
        defer { sqlite3_close(target) }
        guard let backup = sqlite3_backup_init(target, "main", db, "main") else {
            throw DatabaseError.stepFailed("snapshot: " + (target.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"))
        }
        let rc = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard rc == SQLITE_DONE, finish == SQLITE_OK else { throw DatabaseError.stepFailed("snapshot failed (\(rc))") }
        guard sqlite3_exec(target, "PRAGMA journal_mode = DELETE;", nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.stepFailed("snapshot: could not leave WAL mode")
        }
    }

    /// Every clip, including pinboard copies, with whether it is a history row.
    func allClipRows() throws -> [(item: ClipItem, inHistory: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT \(clipColumnsSQL), clips.in_history FROM clips ORDER BY clips.rowid ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [(item: ClipItem, inHistory: Bool)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((readClipRow(stmt), sqlite3_column_int(stmt, 23) != 0))
        }
        return rows
    }

    func allPinboardItems() throws -> [(pinboardID: String, clipID: String, pinnedAt: Date)] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT pinboard_id, clip_id, pinned_at FROM pinboard_items;", -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        var items: [(pinboardID: String, clipID: String, pinnedAt: Date)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let board = columnText(stmt, 0), let clip = columnText(stmt, 1) else { continue }
            items.append((board, clip, Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))))
        }
        return items
    }

    /// Adds imported data without changing anything that already exists. Pinboards are matched by name
    /// (case-insensitive) or created; a clip whose id or content hash already exists is skipped, and only
    /// newly inserted clips are added to pinboards. Runs in one transaction.
    func mergeImported(
        pinboards: [Pinboard],
        clips: [(item: ClipItem, inHistory: Bool)],
        pinboardItems: [(pinboardID: String, clipID: String, pinnedAt: Date)]
    ) throws -> (clips: Int, pinboards: Int) {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            var local = try listPinboards()
            var boardMap: [String: String] = [:]
            var createdBoards = 0
            for board in pinboards {
                if let match = local.first(where: { $0.name.caseInsensitiveCompare(board.name) == .orderedSame }) {
                    boardMap[board.id] = match.id
                    continue
                }
                let id = local.contains(where: { $0.id == board.id }) ? UUID().uuidString : board.id
                let created = try createPinboard(id: id, name: board.name, colorHex: board.colorHex)
                local.append(created)
                boardMap[board.id] = created.id
                createdBoards += 1
            }

            var inserted = Set<String>()
            for row in clips {
                if try insertClipRow(row.item, inHistory: row.inHistory, ignoreConflicts: true) {
                    inserted.insert(row.item.id)
                }
            }
            for link in pinboardItems where inserted.contains(link.clipID) {
                guard let boardID = boardMap[link.pinboardID] else { continue }
                try insertPinboardItem(pinboardID: boardID, clipID: link.clipID, pinnedAt: link.pinnedAt, ignoreConflicts: true)
            }
            try execute("COMMIT;")
            return (inserted.count, createdBoards)
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    // MARK: - Pinboards

    @discardableResult
    public func createPinboard(id: String = UUID().uuidString, name: String, colorHex: String = "#88C0D0") throws -> Pinboard {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try listPinboards()
        let board = Pinboard(id: id, name: trimmed, colorHex: colorHex, sortOrder: existing.count)

        let sql = "INSERT INTO pinboards (id, name, color_hex, sort_order, created_at) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, board.id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, board.name, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, board.colorHex, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 4, Int32(board.sortOrder))
        sqlite3_bind_double(stmt, 5, board.createdAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return board
    }

    public func renamePinboard(id: String, name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = "UPDATE pinboards SET name = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, name.trimmingCharacters(in: .whitespacesAndNewlines), -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func deletePinboard(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        // Drop this pinboard's own copies; history and other pinboards are untouched.
        try run("DELETE FROM clips WHERE in_history = 0 AND id IN (SELECT clip_id FROM pinboard_items WHERE pinboard_id = ?);", [id])
        try run("DELETE FROM pinboard_items WHERE pinboard_id = ?;", [id])
        let sql = "DELETE FROM pinboards WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }


    public func setPinboardColor(id: String, colorHex: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = "UPDATE pinboards SET color_hex = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, colorHex, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Moves a pinboard by delta positions (-1 left, +1 right) and rewrites sort_order.
    public func movePinboard(id: String, by delta: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        var boards = try listPinboards()
        guard let index = boards.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard delta != 0, target >= 0, target < boards.count else { return }
        boards.swapAt(index, target)
        for (order, board) in boards.enumerated() {
            let sql = "UPDATE pinboards SET sort_order = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            sqlite3_bind_int(stmt, 1, Int32(order))
            sqlite3_bind_text(stmt, 2, board.id, -1, SQLITE_TRANSIENT)
            let rc = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            guard rc == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func metaValue(_ key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT value FROM meta WHERE key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return columnText(stmt, 0)
        }
        return nil
    }

    public func setMetaValue(_ key: String, _ value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, value, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func listPinboards() throws -> [Pinboard] {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT id, name, color_hex, sort_order, created_at, coalesce(is_locked, 0) FROM pinboards ORDER BY sort_order ASC, created_at ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        var boards: [Pinboard] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            boards.append(Pinboard(
                id: columnText(stmt, 0) ?? "",
                name: columnText(stmt, 1) ?? "",
                colorHex: columnText(stmt, 2) ?? "#88C0D0",
                sortOrder: Int(sqlite3_column_int(stmt, 3)),
                isLocked: sqlite3_column_int(stmt, 5) != 0,
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            ))
        }
        return boards
    }

    /// Stores an independent copy of the clip in the pinboard, so later edits or deletions of the
    /// original (or of copies in other pinboards) never affect it. Adding the same content twice is a no-op.
    public func assign(clipID: String, toPinboard pinboardID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let source = try getClip(id: clipID) else { return }
        try assignCopy(of: source, toPinboard: pinboardID)
    }

    /// Caller holds the lock.
    private func assignCopy(of source: ClipItem, toPinboard pinboardID: String) throws {
        if try pinboardCopy(matching: source, in: pinboardID) != nil { return }
        let copyID = try copyClip(id: source.id)
        try insertPinboardItem(pinboardID: pinboardID, clipID: copyID, pinnedAt: Date(), ignoreConflicts: true)
    }

    /// The id of a clip in the pinboard with the same content as `source`. Caller holds the lock.
    private func pinboardCopy(matching source: ClipItem, in pinboardID: String) throws -> String? {
        let filesJSON = (try? String(data: JSONEncoder().encode(source.filePaths), encoding: .utf8)) ?? "[]"
        return try scalarText("""
        SELECT c.id FROM clips c JOIN pinboard_items pi ON pi.clip_id = c.id
        WHERE pi.pinboard_id = ? AND c.kind = ? AND c.text_content = ? AND coalesce(c.image_path, '') = ? AND c.file_paths_json = ? LIMIT 1;
        """, [pinboardID, source.kind.rawValue, source.textContent, source.imagePath ?? "", filesJSON])
    }

    /// Removes the clip, or its copy with the same content, from the pinboard. A global search result
    /// lists the pinboards of every copy, so the clip itself may not be the one linked to `pinboardID`.
    public func remove(clipID: String, fromPinboard pinboardID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let linkedID = try linkedClipID(for: clipID, in: pinboardID) else { return }
        try removeLink(clipID: linkedID, fromPinboard: pinboardID)
    }

    /// The clip itself when it is in the pinboard, else the pinboard's copy of its content. Caller holds the lock.
    private func linkedClipID(for clipID: String, in pinboardID: String) throws -> String? {
        if try scalarText("SELECT COUNT(*) FROM pinboard_items WHERE pinboard_id = ? AND clip_id = ?;", [pinboardID, clipID]) != "0" {
            return clipID
        }
        guard let source = try getClip(id: clipID) else { return nil }
        return try pinboardCopy(matching: source, in: pinboardID)
    }

    /// Unlinks a clip and drops it when it was a pinboard copy no other pinboard uses. Caller holds the lock.
    private func removeLink(clipID: String, fromPinboard pinboardID: String) throws {
        try run("DELETE FROM pinboard_items WHERE pinboard_id = ? AND clip_id = ?;", [pinboardID, clipID])
        try run("DELETE FROM clips WHERE id = ? AND in_history = 0 AND id NOT IN (SELECT clip_id FROM pinboard_items);", [clipID])
    }

    /// Copies every clip into the pinboard in one transaction, keeping their order at the front.
    /// Throws, and changes nothing, when the pinboard or any clip does not exist.
    public func bulkAssign(clipIDs: [String], toPinboard pinboardID: String) throws {
        try inTransaction {
            try requirePinboard(pinboardID)
            var sources: [ClipItem] = []
            for clipID in clipIDs {
                guard let source = try getClip(id: clipID) else { throw ClipRestoreError.clipMissing }
                sources.append(source)
            }
            for source in sources.reversed() {
                try assignCopy(of: source, toPinboard: pinboardID)
            }
        }
    }

    /// Removes every clip from the pinboard in one transaction.
    /// Throws, and changes nothing, when the pinboard does not exist or a clip is not in it.
    public func bulkRemove(clipIDs: [String], fromPinboard pinboardID: String) throws {
        try inTransaction {
            try requirePinboard(pinboardID)
            for clipID in clipIDs {
                guard let linkedID = try linkedClipID(for: clipID, in: pinboardID) else { throw ClipRestoreError.clipMissing }
                try removeLink(clipID: linkedID, fromPinboard: pinboardID)
            }
        }
    }

    /// Moves a pinboard item to `newIndex` in its pinboard (clamped) and renumbers the pinboard.
    public func reorderPinboardClip(clipID: String, inPinboard pinboardID: String, toIndex newIndex: Int) throws {
        try inTransaction {
            try requirePinboardOrder()
            var order = try pinboardOrder(pinboardID)
            guard let current = order.firstIndex(of: clipID) else { throw ClipRestoreError.clipMissing }
            order.remove(at: current)
            order.insert(clipID, at: min(max(newIndex, 0), order.count))
            for (position, id) in order.enumerated() {
                try run("UPDATE pinboard_items SET position = ? WHERE pinboard_id = ? AND clip_id = ?;", [String(position), pinboardID, id])
            }
        }
    }

    /// Moves a pinboard item to the front of another pinboard. When the target already holds the same
    /// content, the source item is removed instead of adding a duplicate.
    public func moveClip(id clipID: String, fromPinboard sourceID: String, toPinboard targetID: String) throws {
        guard sourceID != targetID else { return }
        try inTransaction {
            try requirePinboard(targetID)
            try requireLink(clipID: clipID, pinboardID: sourceID)
            guard let clip = try getClip(id: clipID) else { throw ClipRestoreError.clipMissing }
            if try pinboardCopy(matching: clip, in: targetID) != nil {
                try removeLink(clipID: clipID, fromPinboard: sourceID)
                return
            }
            if hasPinboardPosition {
                try run("""
                UPDATE pinboard_items SET pinboard_id = ?1,
                    position = (SELECT coalesce(MIN(position), 0) - 1 FROM pinboard_items WHERE pinboard_id = ?1)
                WHERE pinboard_id = ?2 AND clip_id = ?3;
                """, [targetID, sourceID, clipID])
            } else {
                try run("UPDATE pinboard_items SET pinboard_id = ? WHERE pinboard_id = ? AND clip_id = ?;", [targetID, sourceID, clipID])
            }
        }
    }

    /// Runs body inside BEGIN IMMEDIATE / COMMIT and rolls back when it throws.
    private func inTransaction(_ body: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            try body()
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func requirePinboard(_ pinboardID: String) throws {
        if try scalarText("SELECT COUNT(*) FROM pinboards WHERE id = ?;", [pinboardID]) == "0" {
            throw ClipRestoreError.pinboardMissing
        }
    }

    private func requireLink(clipID: String, pinboardID: String) throws {
        if try scalarText("SELECT COUNT(*) FROM pinboard_items WHERE pinboard_id = ? AND clip_id = ?;", [pinboardID, clipID]) == "0" {
            throw ClipRestoreError.clipMissing
        }
    }

    private func requirePinboardOrder() throws {
        guard hasPinboardPosition else {
            throw DatabaseError.stepFailed(pinboardOrderMigrationWarning ?? "Pinboard ordering is unavailable for this database.")
        }
    }

    /// Clip ids of a pinboard in display order. Caller holds the lock.
    private func pinboardOrder(_ pinboardID: String) throws -> [String] {
        let sql = """
        SELECT cp.clip_id FROM pinboard_items cp JOIN clips ON clips.id = cp.clip_id
        WHERE cp.pinboard_id = ? ORDER BY cp.position ASC, clips.created_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DatabaseError.prepareFailed(lastErrorMessage()) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pinboardID, -1, SQLITE_TRANSIENT)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = columnText(stmt, 0) { ids.append(id) }
        }
        return ids
    }

    public func pinboardIDs(forClip clipID: String) throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT pinboard_id FROM pinboard_items WHERE clip_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, clipID, -1, SQLITE_TRANSIENT)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = columnText(stmt, 0) { ids.append(id) }
        }
        return ids
    }

    private func pinboardMap(forClipIDs clipIDs: [String]) throws -> [String: [String]] {
        guard !clipIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: clipIDs.count).joined(separator: ",")
        let sql = "SELECT clip_id, pinboard_id FROM pinboard_items WHERE clip_id IN (\(placeholders));"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        for (i, id) in clipIDs.enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), id, -1, SQLITE_TRANSIENT)
        }
        var map: [String: [String]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let clipID = columnText(stmt, 0), let boardID = columnText(stmt, 1) {
                map[clipID, default: []].append(boardID)
            }
        }
        return map
    }

    private func readClipRow(_ stmt: OpaquePointer?) -> ClipItem {
        let kindRaw = columnText(stmt, 1) ?? "text"
        let filesJSON = columnText(stmt, 11) ?? "[]"
        let files = (try? JSONDecoder().decode([String].self, from: Data(filesJSON.utf8))) ?? []
        let keywordsJSON = columnText(stmt, 20) ?? "[]"
        let keywords = (try? JSONDecoder().decode([String].self, from: Data(keywordsJSON.utf8))) ?? []
        return ClipItem(
            id: columnText(stmt, 0) ?? "",
            kind: ClipKind(rawValue: kindRaw) ?? .text,
            contentHash: columnText(stmt, 2) ?? "",
            textContent: columnText(stmt, 3) ?? "",
            title: columnText(stmt, 4) ?? "",
            subtitle: columnText(stmt, 5) ?? "",
            urlHost: columnText(stmt, 6),
            codeLanguage: columnText(stmt, 7),
            colorHex: columnText(stmt, 8),
            imagePath: columnText(stmt, 9),
            thumbnailPath: columnText(stmt, 10),
            filePaths: files,
            ocrText: columnText(stmt, 12),
            sourceAppName: columnText(stmt, 13),
            sourceBundleID: columnText(stmt, 14),
            byteSize: Int(sqlite3_column_int(stmt, 15)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17)),
            useCount: Int(sqlite3_column_int(stmt, 18)),
            customTitle: columnText(stmt, 19),
            keywords: keywords,
            rtfData: columnBlob(stmt, 21),
            htmlData: columnText(stmt, 22)
        )
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cStr)
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(stmt, idx))
        guard let bytes = sqlite3_column_blob(stmt, idx), count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func bindOptionalBlob(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Data?) {
        guard let value, !value.isEmpty else {
            sqlite3_bind_null(stmt, idx)
            return
        }
        _ = value.withUnsafeBytes { buffer in
            sqlite3_bind_blob(stmt, idx, buffer.baseAddress, Int32(buffer.count), SQLITE_TRANSIENT)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private func lastErrorMessage() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
    }

    // MARK: - Locked Pinboards (#21a, #21b)

    private func migrateLockedPinboards() throws {
        let hasLocked = columnExists("pinboards", "is_locked")
        let hasEnc = columnExists("clips", "encrypted_payload")
        if hasLocked && hasEnc { return }
        try backupBeforeMigration(suffix: "locked-pinboards")
        try execute("BEGIN IMMEDIATE;")
        do {
            if !hasLocked {
                try execute("ALTER TABLE pinboards ADD COLUMN is_locked INTEGER NOT NULL DEFAULT 0;")
            }
            if !hasEnc {
                try execute("ALTER TABLE clips ADD COLUMN encrypted_payload BLOB;")
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }


    public func isClipInLockedPinboard(id: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let sql = "SELECT 1 FROM pinboard_items cp JOIN pinboards p ON p.id = cp.pinboard_id WHERE cp.clip_id = ? AND p.is_locked = 1 LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    public func setPinboardLocked(id: String, locked: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        do {
            let sql = "UPDATE pinboards SET is_locked = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw NSError(domain: "DatabaseStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, locked ? 1 : 0)
            sqlite3_bind_text(stmt, 2, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw NSError(domain: "DatabaseStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
        }
    }

    public func lockedPinboardIDs() throws -> Set<String> {
        var result: Set<String> = []
        let sql = "SELECT id FROM pinboards WHERE coalesce(is_locked, 0) != 0;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return result }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { result.insert(String(cString: c)) }
        }
        return result
    }

    @discardableResult
    public func addClipToLockedPinboard(clipID: String, pinboardID: String, action: LockedPinboardAddAction, key: SymmetricKey) throws -> ClipItem {
        guard let source = try getClip(id: clipID) else {
            throw NSError(domain: "DatabaseStore", code: 404, userInfo: [NSLocalizedDescriptionKey: "Clip not found"])
        }
        let payload = LockedClipPayload(
            textContent: source.textContent,
            title: source.title,
            subtitle: source.subtitle,
            ocrText: source.ocrText,
            customTitle: source.customTitle,
            keywords: source.keywords,
            imagePath: source.imagePath,
            thumbnailPath: source.thumbnailPath
        )
        let encrypted = try LockedPinboardCrypto.encryptPayload(payload, using: key)
        try assign(clipID: clipID, toPinboard: pinboardID)
        var unlocked = ClipQuery(pinboardID: pinboardID, limit: 500)
        unlocked.unlockedPinboardIDs = [pinboardID]
        guard let copy = try fetchClips(query: unlocked).first(where: { Self.baseContentHash($0.contentHash) == Self.baseContentHash(source.contentHash) }) else {
            throw NSError(domain: "DatabaseStore", code: 500, userInfo: [NSLocalizedDescriptionKey: "Locked pinboard copy missing"])
        }
        lock.lock(); defer { lock.unlock() }
        do {
            try execute("BEGIN IMMEDIATE;")
            do {
                let upd = "UPDATE clips SET text_content = ?, title = ?, subtitle = ?, ocr_text = NULL, custom_title = NULL, keywords_json = ?, encrypted_payload = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, upd, -1, &stmt, nil) == SQLITE_OK else { throw NSError(domain: "DatabaseStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, "[Locked]", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                sqlite3_bind_text(stmt, 2, "[Locked]", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                sqlite3_bind_text(stmt, 3, "", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                sqlite3_bind_text(stmt, 4, "[]", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                _ = encrypted.withUnsafeBytes { ptr in
                    sqlite3_bind_blob(stmt, 5, ptr.baseAddress, Int32(encrypted.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
                sqlite3_bind_text(stmt, 6, copy.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw NSError(domain: "DatabaseStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
                // Remove from FTS so no plaintext tokens remain searchable
                try execute("DELETE FROM clips_fts WHERE rowid = (SELECT rowid FROM clips WHERE id = '\(copy.id)');")
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
        if action == .move {
            if let thumb = source.thumbnailPath, FileManager.default.fileExists(atPath: thumb) {
                try? FileManager.default.removeItem(atPath: thumb)
            }
            try deleteClip(id: clipID)
        }
        return try getClip(id: copy.id) ?? copy
    }

    public func decryptClip(_ clip: ClipItem, using key: SymmetricKey) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        let blob: Data? = try {
            let sql = "SELECT encrypted_payload FROM clips WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw NSError(domain: "DatabaseStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, clip.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { return nil as Data? }
            let len = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: bytes, count: len)
        }()
        guard let blob else { return clip }
        let payload = try LockedPinboardCrypto.decryptPayload(blob, using: key)
        return ClipItem(
            id: clip.id,
            kind: clip.kind,
            contentHash: clip.contentHash,
            textContent: payload.textContent,
            title: payload.title,
            subtitle: payload.subtitle,
            urlHost: clip.urlHost,
            codeLanguage: clip.codeLanguage,
            colorHex: clip.colorHex,
            imagePath: payload.imagePath ?? clip.imagePath,
            thumbnailPath: payload.thumbnailPath ?? clip.thumbnailPath,
            filePaths: clip.filePaths,
            ocrText: payload.ocrText,
            sourceAppName: clip.sourceAppName,
            sourceBundleID: clip.sourceBundleID,
            byteSize: clip.byteSize,
            createdAt: clip.createdAt,
            updatedAt: clip.updatedAt,
            pinboardIDs: clip.pinboardIDs,
            customTitle: payload.customTitle,
            keywords: payload.keywords,
            rtfData: clip.rtfData,
            htmlData: clip.htmlData
        )
    }
}