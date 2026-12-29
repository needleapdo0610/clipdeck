import Foundation
import Testing
@testable import ClipdeckCore

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-batch2-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func clip(
    _ text: String,
    kind: ClipKind = .text,
    imagePath: String? = nil,
    thumbnailPath: String? = nil,
    filePaths: [String] = [],
    updatedAt: Date = Date()
) -> ClipItem {
    ClipItem(
        kind: imagePath == nil ? kind : .image,
        contentHash: DatabaseStore.sha256Hex(text),
        textContent: text,
        title: text,
        imagePath: imagePath,
        thumbnailPath: thumbnailPath,
        filePaths: filePaths,
        createdAt: updatedAt,
        updatedAt: updatedAt
    )
}

private func snapshot(_ store: DatabaseStore, _ id: String) throws -> DeletedClipSnapshot {
    let item = try #require(try store.getClip(id: id))
    return DeletedClipSnapshot(item: item, pinboardIDs: item.pinboardIDs)
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

// MARK: - #10 Undo

@Suite("#10 Undo deletion and edits")
struct UndoTests {
    @Test("Deleting a history clip and undoing restores it with labels, dates and search")
    func historyClip() throws {
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, mediaDirectory: try tempDir())
        let inserted = try store.insertOrBump(clip("hello undo"))
        try store.setLabels(clipID: inserted.id, customTitle: "Greeting", keywords: ["hi"])
        let deleted = try snapshot(store, inserted.id)

        try store.deleteClip(id: inserted.id)
        undo.record(.deleteClips([deleted]))
        #expect(undo.canUndo)
        #expect(undo.lastSummary == "Delete Clip")
        #expect(try store.fetchClips().isEmpty)

        let entry = try #require(undo.pop())
        guard case .deleteClips(let snapshots) = entry else { Issue.record("unexpected entry \(entry)"); return }
        try store.restoreClips(snapshots)
        undo.discard(entry)

        #expect(!undo.canUndo)
        #expect(try store.getClip(id: inserted.id) == deleted.item)
        #expect(try store.fetchClips().map(\.id) == [inserted.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "undo")).map(\.id) == [inserted.id])
    }

    @Test("Undoing a pinboard copy deletion puts it back in its pinboard only")
    func pinboardCopy() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(clip("pinned text"))
        let board = try store.createPinboard(name: "Work")
        try store.assign(clipID: original.id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        let deleted = try snapshot(store, copy.id)
        #expect(deleted.pinboardIDs == [board.id])

        try store.deleteClip(id: copy.id)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).isEmpty)

        try store.restoreClip(deleted.item, pinboardIDs: deleted.pinboardIDs)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).map(\.id) == [copy.id])
        #expect(try store.fetchClips().map(\.id) == [original.id])
    }

    @Test("Shared media survives while referenced and is deleted once the last undo entry expires")
    func sharedImage() throws {
        let media = try tempDir()
        let image = media.appendingPathComponent("abc.png")
        let thumb = media.appendingPathComponent("abc_thumb.png")
        try Data([1, 2, 3]).write(to: image)
        try Data([4, 5, 6]).write(to: thumb)
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, capacity: 1, mediaDirectory: media)
        let original = try store.insertOrBump(clip("shared image", imagePath: image.path, thumbnailPath: thumb.path))
        let board = try store.createPinboard(name: "Images")
        try store.assign(clipID: original.id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)

        // The history clip goes, but the pinboard copy still uses the files.
        let historyEntry = ClipUndoEntry.deleteClips([try snapshot(store, original.id)])
        try store.deleteClip(id: original.id)
        undo.record(historyEntry)
        #expect(undo.discardedMediaPaths(whenDropping: historyEntry).isEmpty)
        undo.record(.editLabels(clipID: "other", previousTitle: nil, previousKeywords: []))
        #expect(exists(image) && exists(thumb))

        // The copy goes too; the pending undo entry keeps the files on disk, even against pruning.
        let copyEntry = ClipUndoEntry.deleteClips([try snapshot(store, copy.id)])
        try store.deleteClip(id: copy.id)
        undo.record(copyEntry)
        #expect(try store.isMediaPathReferenced(image.path) == false)
        #expect(store.removeMediaIfUnreferenced(image.path, mediaDirectory: media) == false)
        #expect(Set(undo.discardedMediaPaths(whenDropping: copyEntry)) == [image.path, thumb.path])
        #expect(exists(image) && exists(thumb))

        // Undo restores it with its files intact.
        let popped = try #require(undo.pop())
        guard case .deleteClips(let snapshots) = popped else { Issue.record("unexpected entry"); return }
        try store.restoreClips(snapshots)
        #expect(undo.discard(popped).isEmpty)
        #expect(exists(image) && exists(thumb))

        // Delete again and let the entry expire: nothing uses the files any more.
        let again = ClipUndoEntry.deleteClips([try snapshot(store, copy.id)])
        try store.deleteClip(id: copy.id)
        undo.record(again)
        undo.record(.editLabels(clipID: "other", previousTitle: nil, previousKeywords: []))
        #expect(!exists(image))
        #expect(!exists(thumb))
    }

    @Test("Undoing a label edit restores the previous title and keywords")
    func labelEdit() throws {
        let store = try DatabaseStore(path: ":memory:")
        let undo = ClipUndoManager(store: store, mediaDirectory: try tempDir())
        let item = try store.insertOrBump(clip("labelled"))
        try store.setLabels(clipID: item.id, customTitle: "Old", keywords: ["a"])
        let before = try #require(try store.getClip(id: item.id))

        undo.record(.editLabels(clipID: item.id, previousTitle: before.customTitle, previousKeywords: before.keywords))
        try store.setLabels(clipID: item.id, customTitle: "New", keywords: ["b"])
        #expect(undo.lastSummary == "Title Edit")

        let entry = try #require(undo.pop())
        guard case .editLabels(let clipID, let title, let keywords) = entry else { Issue.record("unexpected entry"); return }
        try store.setLabels(clipID: clipID, customTitle: title, keywords: keywords)
        let after = try #require(try store.getClip(id: item.id))
        #expect(after.customTitle == "Old")
        #expect(after.keywords == ["a"])
    }

    @Test("A failed restore throws and leaves the database unchanged")
    func restoreFailure() throws {
        let store = try DatabaseStore(path: ":memory:")

        // Same content copied again after the delete.
        let first = try store.insertOrBump(clip("again"))
        let deletedFirst = try snapshot(store, first.id)
        try store.deleteClip(id: first.id)
        let recopied = try store.insertOrBump(clip("again"))
        #expect(throws: ClipRestoreError.clipExists) { try store.restoreClips([deletedFirst]) }
        #expect(try store.fetchClips().map(\.id) == [recopied.id])

        // The pinboard was deleted after the copy.
        let source = try store.insertOrBump(clip("boarded"))
        let board = try store.createPinboard(name: "Gone")
        try store.assign(clipID: source.id, toPinboard: board.id)
        let copy = try #require(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).first)
        let deletedCopy = try snapshot(store, copy.id)
        try store.deletePinboard(id: board.id)
        #expect(throws: ClipRestoreError.pinboardMissing) { try store.restoreClips([deletedCopy]) }
        #expect(try store.getClip(id: copy.id) == nil)

        // A batch is all or nothing.
        let valid = try store.insertOrBump(clip("valid"))
        let deletedValid = try snapshot(store, valid.id)
        try store.deleteClip(id: valid.id)
        #expect(throws: ClipRestoreError.pinboardMissing) { try store.restoreClips([deletedValid, deletedCopy]) }
        #expect(try store.getClip(id: valid.id) == nil)
    }

    @Test("The stack keeps the newest 25 entries")
    func bounded() {
        let undo = ClipUndoManager(store: try! DatabaseStore(path: ":memory:"), mediaDirectory: FileManager.default.temporaryDirectory)
        for index in 0..<30 {
            undo.record(.editLabels(clipID: "c\(index)", previousTitle: nil, previousKeywords: []))
        }
        var popped: [String] = []
        while let entry = undo.pop() {
            if case .editLabels(let clipID, _, _) = entry { popped.append(clipID) }
        }
        #expect(popped.count == ClipUndoManager.defaultCapacity)
        #expect(popped.first == "c29")
        #expect(popped.last == "c5")
        #expect(!undo.canUndo)
        #expect(undo.lastSummary == nil)
    }

    @Test("⌘Z maps to undo unless a non-empty search is being edited")
    func shortcut() {
        func action(_ key: UInt16, cmd: Bool = true, shift: Bool = false, opt: Bool = false, context: ShortcutContext) -> DrawerShortcut {
            ShortcutDispatcher.action(keyCode: key, command: cmd, shift: shift, option: opt, context: context)
        }
        #expect(action(6, context: ShortcutContext(searchIsEmpty: true, searchIsEditing: true)) == .undo)
        #expect(action(6, context: ShortcutContext(searchIsEmpty: false, searchIsEditing: false)) == .undo)
        #expect(action(6, context: ShortcutContext(searchIsEmpty: false, searchIsEditing: true)) == .none)
        #expect(action(6, context: ShortcutContext(searchIsEmpty: true, searchIsEditing: true, hasMarkedText: true)) == .none)
        #expect(action(6, shift: true, context: ShortcutContext(searchIsEmpty: true, searchIsEditing: false)) == .none)
        #expect(action(6, opt: true, context: ShortcutContext(searchIsEmpty: true, searchIsEditing: false)) == .none)
        #expect(action(6, cmd: false, context: ShortcutContext(searchIsEmpty: true, searchIsEditing: false)) == .none)
    }
}

// MARK: - #8 Retention

@Suite("#8 Time-based and unlimited retention")
struct RetentionTests {
    private let now = Date(timeIntervalSince1970: 1_000_000_000)

    @Test("Settings without a retention policy decode as count limit")
    func decoding() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(ClipdeckSettings.self, from: Data("{}".utf8)).retentionPolicy == .countLimit)
        #expect(try decoder.decode(ClipdeckSettings.self, from: Data(#"{"historyLimit": 250}"#.utf8)).retentionPolicy == .countLimit)
        #expect(try decoder.decode(ClipdeckSettings.self, from: Data(#"{"retentionPolicy": "oneWeek"}"#.utf8)).retentionPolicy == .oneWeek)
        let unknown = try decoder.decode(ClipdeckSettings.self, from: Data(#"{"retentionPolicy": "decade", "historyLimit": 250}"#.utf8))
        #expect(unknown.retentionPolicy == .countLimit)
        #expect(unknown.historyLimit == 250)

        var settings = ClipdeckSettings()
        settings.retentionPolicy = .forever
        let roundTrip = try decoder.decode(ClipdeckSettings.self, from: JSONEncoder().encode(settings))
        #expect(roundTrip == settings)
    }

    @Test("Titles and intervals")
    func titles() {
        #expect(RetentionPolicy.allCases.map(\.title) == ["Count limit", "1 day", "1 week", "1 month", "1 year", "Forever"])
        #expect(RetentionPolicy.oneDay.timeInterval == 86_400)
        #expect(RetentionPolicy.oneWeek.timeInterval == TimeInterval(7 * 86_400))
        #expect(RetentionPolicy.oneMonth.timeInterval == TimeInterval(30 * 86_400))
        #expect(RetentionPolicy.oneYear.timeInterval == TimeInterval(365 * 86_400))
        #expect(RetentionPolicy.countLimit.timeInterval == nil)
        #expect(RetentionPolicy.forever.timeInterval == nil)
    }

    @Test("Time-based policies delete only clips older than the limit", arguments: [RetentionPolicy.oneDay, .oneWeek, .oneMonth, .oneYear])
    func boundaries(policy: RetentionPolicy) throws {
        let store = try DatabaseStore(path: ":memory:")
        let age = try #require(policy.timeInterval)
        let older = try store.insertOrBump(clip("older", updatedAt: now.addingTimeInterval(-age - 1)))
        let exact = try store.insertOrBump(clip("exact", updatedAt: now.addingTimeInterval(-age)))
        let newer = try store.insertOrBump(clip("newer", updatedAt: now.addingTimeInterval(-age + 1)))

        #expect(try store.countEligibleForPruning(policy: policy, countLimit: 0, now: now) == 1)
        #expect(try store.prune(policy: policy, countLimit: 0, now: now, mediaDirectory: try tempDir()) == 1)
        let remaining = Set(try store.fetchClips().map(\.id))
        #expect(remaining == [exact.id, newer.id])
        #expect(!remaining.contains(older.id))
    }

    @Test("Forever keeps everything")
    func forever() throws {
        let store = try DatabaseStore(path: ":memory:")
        _ = try store.insertOrBump(clip("ancient", updatedAt: Date(timeIntervalSince1970: 0)))
        #expect(try store.countEligibleForPruning(policy: .forever, countLimit: 0, now: now) == 0)
        #expect(try store.prune(policy: .forever, countLimit: 0, now: now, mediaDirectory: try tempDir()) == 0)
        #expect(try store.totalClipCount() == 1)
    }

    @Test("Count limit keeps the most recent clips")
    func countLimit() throws {
        let store = try DatabaseStore(path: ":memory:")
        let ids = try (0..<5).map { try store.insertOrBump(clip("clip \($0)", updatedAt: now.addingTimeInterval(Double($0)))).id }
        #expect(try store.countEligibleForPruning(policy: .countLimit, countLimit: 3, now: now) == 2)
        #expect(try store.prune(policy: .countLimit, countLimit: 3, now: now, mediaDirectory: try tempDir()) == 2)
        #expect(try store.fetchClips().map(\.id) == [ids[4], ids[3], ids[2]])
    }

    @Test("Pruning never touches pinboard items and keeps media they use")
    func pinboardsPreserved() throws {
        let media = try tempDir()
        let shared = media.appendingPathComponent("shared.png")
        let lonely = media.appendingPathComponent("lonely.png")
        let outside = try tempDir().appendingPathComponent("outside.png")
        for url in [shared, lonely, outside] { try Data([7]).write(to: url) }
        let store = try DatabaseStore(path: ":memory:")
        let old = now.addingTimeInterval(-2 * 86_400)
        let pinned = try store.insertOrBump(clip("pinned image", imagePath: shared.path, updatedAt: old))
        _ = try store.insertOrBump(clip("lonely image", imagePath: lonely.path, updatedAt: old))
        _ = try store.insertOrBump(clip("outside image", imagePath: outside.path, updatedAt: old))
        let board = try store.createPinboard(name: "Keep")
        try store.assign(clipID: pinned.id, toPinboard: board.id)

        #expect(try store.countEligibleForPruning(policy: .oneDay, countLimit: 0, now: now) == 3)
        #expect(try store.prune(policy: .oneDay, countLimit: 0, now: now, mediaDirectory: media) == 3)
        #expect(try store.fetchClips().isEmpty)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: board.id)).count == 1)
        #expect(exists(shared))
        #expect(!exists(lonely))
        #expect(exists(outside))
        #expect(try store.countEligibleForPruning(policy: .countLimit, countLimit: 0, now: now) == 0)
    }
}

// MARK: - #51 Backup

@Suite("#51 Local backup and migration")
struct BackupTests {
    private struct Fixture {
        let store: DatabaseStore
        let media: URL
        let text: ClipItem
        let gif: ClipItem
        let png: ClipItem
        let files: ClipItem
        let board: Pinboard
    }

    private func makeFixture() throws -> Fixture {
        let media = try tempDir()
        let gifURL = media.appendingPathComponent("anim.gif")
        let pngURL = media.appendingPathComponent("photo.png")
        let thumbURL = media.appendingPathComponent("photo_thumb.png")
        try Data("GIF89a-frames".utf8).write(to: gifURL)
        try Data([0x89, 0x50, 0x4E, 0x47, 1]).write(to: pngURL)
        try Data([0x89, 0x50, 0x4E, 0x47, 2]).write(to: thumbURL)

        let store = try DatabaseStore(path: ":memory:")
        let text = try store.insertOrBump(clip("hello backup"))
        try store.setLabels(clipID: text.id, customTitle: "Greeting", keywords: ["intro", "demo"])
        let gif = try store.insertOrBump(clip("gif clip", imagePath: gifURL.path, thumbnailPath: gifURL.path))
        let png = try store.insertOrBump(clip("png clip", imagePath: pngURL.path, thumbnailPath: thumbURL.path))
        let files = try store.insertOrBump(clip("files", kind: .file, filePaths: ["/tmp/a.txt", "/tmp/b.txt"]))
        let board = try store.createPinboard(name: "Work", colorHex: "#A3BE8C")
        try store.assign(clipID: text.id, toPinboard: board.id)
        return Fixture(store: store, media: media, text: text, gif: gif, png: png, files: files, board: board)
    }

    private func archiveURL() throws -> URL {
        try tempDir().appendingPathComponent("test.\(ClipdeckBackup.fileExtension)")
    }

    private func verifyImported(_ fixture: Fixture, into store: DatabaseStore, media: URL) throws {
        let history = try store.fetchClips()
        #expect(Set(history.map(\.id)) == [fixture.text.id, fixture.gif.id, fixture.png.id, fixture.files.id])

        let text = try #require(try store.getClip(id: fixture.text.id))
        #expect(text.customTitle == "Greeting")
        #expect(text.keywords == ["intro", "demo"])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "backup")).map(\.textContent) == [fixture.text.textContent])

        let gif = try #require(try store.getClip(id: fixture.gif.id))
        #expect(gif.imagePath == media.appendingPathComponent("anim.gif").path)
        #expect(FileManager.default.contents(atPath: gif.imagePath ?? "") == Data("GIF89a-frames".utf8))
        #expect(try store.fetchClips(query: ClipQuery(gifOnly: true)).map(\.id) == [fixture.gif.id])

        let png = try #require(try store.getClip(id: fixture.png.id))
        #expect(png.thumbnailPath == media.appendingPathComponent("photo_thumb.png").path)
        #expect(exists(media.appendingPathComponent("photo_thumb.png")))

        let files = try #require(try store.getClip(id: fixture.files.id))
        #expect(files.kind == .file)
        #expect(files.filePaths == ["/tmp/a.txt", "/tmp/b.txt"])

        let boards = try store.listPinboards()
        #expect(boards.map(\.name) == ["Work"])
        let pinned = try store.fetchClips(query: ClipQuery(pinboardID: try #require(boards.first).id))
        #expect(pinned.map(\.textContent) == ["hello backup"])
        #expect(pinned.first?.customTitle == "Greeting")
    }

    @Test("Unencrypted round trip keeps text, GIF, images, files, pinboards and labels")
    func roundTrip() throws {
        let fixture = try makeFixture()
        let url = try archiveURL()
        let exported = try ClipdeckBackup.exportArchive(from: fixture.store, mediaDirectory: fixture.media, to: url)
        #expect(exported == BackupSummary(clipsCount: 5, pinboardsCount: 1, mediaFilesCount: 3, encrypted: false))
        #expect(try ClipdeckBackup.isEncryptedArchive(at: url) == false)

        let destination = try DatabaseStore(path: ":memory:")
        let media = try tempDir()
        let imported = try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media)
        #expect(imported == BackupSummary(clipsCount: 5, pinboardsCount: 1, mediaFilesCount: 3, encrypted: false))
        try verifyImported(fixture, into: destination, media: media)
    }

    @Test("Encrypted round trip needs the right password")
    func encrypted() throws {
        let fixture = try makeFixture()
        let url = try archiveURL()
        let exported = try ClipdeckBackup.exportArchive(from: fixture.store, mediaDirectory: fixture.media, to: url, password: "s3cret")
        #expect(exported.encrypted)
        #expect(try ClipdeckBackup.isEncryptedArchive(at: url))
        let raw = try Data(contentsOf: url)
        #expect(raw.range(of: Data("hello backup".utf8)) == nil)

        let destination = try DatabaseStore(path: ":memory:")
        let media = try tempDir()
        #expect(throws: BackupError.wrongPassword) { try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media) }
        #expect(throws: BackupError.wrongPassword) { try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media, password: "wrong") }
        #expect(try destination.fetchClips().isEmpty)

        let imported = try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media, password: "s3cret")
        #expect(imported.encrypted)
        #expect(imported.clipsCount == 5)
        try verifyImported(fixture, into: destination, media: media)
    }

    @Test("Importing merges without overwriting clips, pinboards or media files")
    func mergeKeepsExisting() throws {
        let fixture = try makeFixture()
        let url = try archiveURL()
        try ClipdeckBackup.exportArchive(from: fixture.store, mediaDirectory: fixture.media, to: url)

        // Re-importing into the source adds nothing.
        let again = try ClipdeckBackup.importArchive(from: url, into: fixture.store, mediaDirectory: fixture.media)
        #expect(again == BackupSummary(clipsCount: 0, pinboardsCount: 0, mediaFilesCount: 0, encrypted: false))
        #expect(try fixture.store.fetchClips().count == 4)

        // A store with the same text under its own title, a same-named pinboard and a same-named media file.
        let destination = try DatabaseStore(path: ":memory:")
        let media = try tempDir()
        try Data("local gif".utf8).write(to: media.appendingPathComponent("anim.gif"))
        let local = try destination.insertOrBump(clip("hello backup"))
        try destination.setLabels(clipID: local.id, customTitle: "Mine", keywords: [])
        let localBoard = try destination.createPinboard(name: "work")

        let imported = try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media)
        #expect(imported.pinboardsCount == 0)
        #expect(imported.mediaFilesCount == 2)
        #expect(imported.clipsCount == 4)
        #expect(try destination.getClip(id: local.id)?.customTitle == "Mine")
        #expect(try destination.getClip(id: fixture.text.id) == nil)
        #expect(try destination.listPinboards().map(\.id) == [localBoard.id])
        #expect(try destination.fetchClips(query: ClipQuery(pinboardID: localBoard.id)).map(\.textContent) == ["hello backup"])
        #expect(FileManager.default.contents(atPath: media.appendingPathComponent("anim.gif").path) == Data("local gif".utf8))
    }

    @Test("Corrupt, truncated and future archives are rejected")
    func corrupt() throws {
        let fixture = try makeFixture()
        let url = try archiveURL()
        try ClipdeckBackup.exportArchive(from: fixture.store, mediaDirectory: fixture.media, to: url)
        let valid = try Data(contentsOf: url)
        let destination = try DatabaseStore(path: ":memory:")
        let media = try tempDir()
        let bad = try archiveURL()

        try Data("not a backup at all".utf8).write(to: bad)
        #expect(throws: BackupError.invalidArchive) { try ClipdeckBackup.importArchive(from: bad, into: destination, mediaDirectory: media) }

        try valid.prefix(valid.count / 2).write(to: bad)
        #expect(throws: BackupError.invalidArchive) { try ClipdeckBackup.importArchive(from: bad, into: destination, mediaDirectory: media) }

        var future = valid
        future[ClipdeckBackup.magic.count] = 99
        try future.write(to: bad)
        #expect(throws: BackupError.unsupportedVersion) { try ClipdeckBackup.importArchive(from: bad, into: destination, mediaDirectory: media) }

        let encryptedURL = try archiveURL()
        try ClipdeckBackup.exportArchive(from: fixture.store, mediaDirectory: fixture.media, to: encryptedURL, password: "pw")
        let encrypted = try Data(contentsOf: encryptedURL)
        try encrypted.prefix(ClipdeckBackup.magic.count + 2 + ClipdeckBackup.saltLength + 4).write(to: bad)
        #expect(throws: BackupError.invalidArchive) { try ClipdeckBackup.importArchive(from: bad, into: destination, mediaDirectory: media, password: "pw") }

        #expect(try destination.fetchClips().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path).isEmpty)
    }

    @Test("Unsafe media names are rejected before anything is written", arguments: ["../evil.png", "/etc/passwd"])
    func unsafePath(name: String) throws {
        let payload = ClipdeckBackup.Payload(database: Data(), media: [.init(name: "fine.png", data: Data([1])), .init(name: name, data: Data([6, 6, 6]))])
        let url = try archiveURL()
        try ClipdeckBackup.pack(payload, password: nil).write(to: url)
        let root = try tempDir()
        let media = root.appendingPathComponent("Media", isDirectory: true)
        let destination = try DatabaseStore(path: ":memory:")

        #expect(throws: BackupError.unsafePath(name)) { try ClipdeckBackup.importArchive(from: url, into: destination, mediaDirectory: media) }
        #expect(!exists(media.appendingPathComponent("fine.png")))
        #expect(!exists(root.appendingPathComponent("evil.png")))
    }

    @Test("Safe media names are single file names")
    func safeNames() {
        #expect(ClipdeckBackup.isSafeRelativePath("0123abcd.gif"))
        #expect(ClipdeckBackup.isSafeRelativePath("hash_thumb.png"))
        for name in ["", ".", "..", "../evil.png", "/etc/passwd", "a/../b", "dir/file.png", "a\\b.png", "a\0b.png"] {
            #expect(!ClipdeckBackup.isSafeRelativePath(name), "\(name)")
        }
    }
}
