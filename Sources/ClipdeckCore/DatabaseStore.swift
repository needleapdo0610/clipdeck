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

public final class DatabaseStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String
    /// False only for a read-only open of a database the app has not migrated yet.
    private var hasLabelColumns = true
    /// Set when the label columns could not be added or backed up; the app keeps running without labels.
    public private(set) var labelMigrationWarning: String?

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
    }

    /// Columns read by `readClipRow`, in index order.
    private var clipColumnsSQL: String {
        """
        clips.id, clips.kind, clips.content_hash, clips.text_content, clips.title, clips.subtitle, \
        clips.url_host, clips.code_language, clips.color_hex, clips.image_path, clips.thumbnail_path, \
        clips.file_paths_json, clips.ocr_text, clips.source_app_name, clips.source_bundle_id, \
        clips.byte_size, clips.created_at, clips.updated_at, clips.use_count, \
        \(hasLabelColumns ? "clips.custom_title, clips.keywords_json" : "NULL, '[]'")
        """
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
            try backupBeforeLabelMigration()
            try addLabelColumns()
        } catch {
            labelMigrationWarning = "Titles and keywords are unavailable: " + error.localizedDescription
            NSLog("Clipdeck label migration failed: %@", error.localizedDescription)
        }
        hasLabelColumns = columnExists("clips", "custom_title") && columnExists("clips", "keywords_json")
        try separatePinboardCopies()
    }

    /// Copies the database (including its WAL) next to itself before the label columns are added.
    /// Skipped for new or in-memory databases and when both columns already exist.
    private func backupBeforeLabelMigration() throws {
        guard path != ":memory:",
              !(columnExists("clips", "custom_title") && columnExists("clips", "keywords_json")),
              (try? scalarText("SELECT COUNT(*) FROM clips;", [])) != "0" else { return }
        // One fixed name: an existing backup is from the first attempt and is kept as is.
        let destination = path + ".before-labels.bak"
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

    /// Inserts an independent pinboard copy of a clip. Media files are content-addressed and never deleted, so paths are shared safely.
    private func copyClip(id: String) throws -> String {
        let newID = UUID().uuidString
        let labelColumns = hasLabelColumns ? ", custom_title, keywords_json" : ""
        let labelValues = hasLabelColumns ? ", custom_title, keywords_json" : ""
        try run("""
        INSERT INTO clips (id, kind, content_hash, text_content, title, subtitle, url_host, code_language, color_hex,
            image_path, thumbnail_path, file_paths_json, ocr_text, source_app_name, source_bundle_id, byte_size, created_at, updated_at, use_count, in_history\(labelColumns))
        SELECT ?, kind, content_hash || ':pinboard:' || ?, text_content, title, subtitle, url_host, code_language, color_hex,
            image_path, thumbnail_path, file_paths_json, ocr_text, source_app_name, source_bundle_id, byte_size, created_at, updated_at, use_count, 0\(labelValues)
        FROM clips WHERE id = ?;
        """, [newID, newID, id])
        return newID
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
            let sql = "UPDATE clips SET updated_at = ?, use_count = use_count + 1, source_app_name = coalesce(?, source_app_name), source_bundle_id = coalesce(?, source_bundle_id) WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now)
            bindOptionalText(stmt, 2, item.sourceAppName)
            bindOptionalText(stmt, 3, item.sourceBundleID)
            sqlite3_bind_text(stmt, 4, existing.id, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
            return (try getClip(id: existing.id)) ?? existing
        }

        let sql = """
        INSERT INTO clips (
            id, kind, content_hash, text_content, title, subtitle,
            url_host, code_language, color_hex, image_path, thumbnail_path,
            file_paths_json, ocr_text, source_app_name, source_bundle_id,
            byte_size, created_at, updated_at, use_count
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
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
        sqlite3_bind_int(stmt, 16, Int32(item.byteSize))
        sqlite3_bind_double(stmt, 17, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 18, item.updatedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 19, Int32(item.useCount))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return item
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

        let trimmedSearch = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSearch.isEmpty else {
            return try executeFetch(query: query, ftsMatch: nil, likePattern: nil)
        }
        let pattern = "%\(trimmedSearch)%"
        var contentResults: [ClipItem] = []
        if let ftsQuery = buildFTSQuery(trimmedSearch) {
            contentResults = try executeFetch(query: query, ftsMatch: ftsQuery, likePattern: nil)
        }
        if contentResults.isEmpty {
            contentResults = try executeFetch(query: query, ftsMatch: nil, likePattern: pattern)
        }
        guard hasLabelColumns else { return contentResults }

        // FTS does not index labels, and SQLite LIKE folds case only for ASCII and would also match the
        // stored JSON's punctuation. Labeled clips are few, so match all of them here in Swift instead.
        let labelResults = try executeFetch(query: query, ftsMatch: nil, likePattern: nil, labeledOnly: true)
            .filter { ClipLabels.matchesLabels($0, query: trimmedSearch) }
        let labelIDs = Set(labelResults.map(\.id))
        let merged = labelResults + contentResults.filter { !labelIDs.contains($0.id) }
        return Array(merged.prefix(max(1, query.limit)))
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

        if let pinboardID = query.pinboardID {
            joins.append("JOIN pinboard_items ON pinboard_items.clip_id = clips.id")
            clauses.append("pinboard_items.pinboard_id = ?")
            bindings.append(pinboardID)
        } else {
            // History, All, and kind tabs never show the independent copies stored in pinboards.
            clauses.append("clips.in_history = 1")
        }

        if let kind = query.kind {
            clauses.append("clips.kind = ?")
            bindings.append(kind.rawValue)
        }

        if query.gifOnly {
            clauses.append("clips.kind = 'image' AND lower(coalesce(clips.image_path, '')) LIKE '%.gif'")
        }

        var sql = "SELECT \(clipColumnsSQL) FROM clips"
        if !joins.isEmpty { sql += " " + joins.joined(separator: " ") }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY clips.updated_at DESC LIMIT ?;"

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
        let sql = "SELECT id, name, color_hex, sort_order, created_at FROM pinboards ORDER BY sort_order ASC, created_at ASC;"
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
        let filesJSON = (try? String(data: JSONEncoder().encode(source.filePaths), encoding: .utf8)) ?? "[]"
        let duplicate = try scalarText("""
        SELECT c.id FROM clips c JOIN pinboard_items pi ON pi.clip_id = c.id
        WHERE pi.pinboard_id = ? AND c.kind = ? AND c.text_content = ? AND coalesce(c.image_path, '') = ? AND c.file_paths_json = ? LIMIT 1;
        """, [pinboardID, source.kind.rawValue, source.textContent, source.imagePath ?? "", filesJSON])
        if duplicate != nil { return }
        let copyID = try copyClip(id: clipID)
        let sql = "INSERT OR IGNORE INTO pinboard_items (pinboard_id, clip_id, pinned_at) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pinboardID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, copyID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func remove(clipID: String, fromPinboard pinboardID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try run("DELETE FROM pinboard_items WHERE pinboard_id = ? AND clip_id = ?;", [pinboardID, clipID])
        try run("DELETE FROM clips WHERE id = ? AND in_history = 0 AND id NOT IN (SELECT clip_id FROM pinboard_items);", [clipID])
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
            keywords: keywords
        )
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cStr)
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
}
