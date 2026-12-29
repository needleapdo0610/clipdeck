import Foundation

public struct DeletedClipSnapshot: Equatable, Sendable {
    public let item: ClipItem
    public let pinboardIDs: [String]

    public init(item: ClipItem, pinboardIDs: [String]) {
        self.item = item
        self.pinboardIDs = pinboardIDs
    }

    var mediaPaths: [String] {
        var paths: [String] = []
        for path in [item.imagePath, item.thumbnailPath].compactMap({ $0 }) where !paths.contains(path) {
            paths.append(path)
        }
        return paths
    }
}

public enum ClipUndoEntry: Equatable, Sendable {
    case deleteClips([DeletedClipSnapshot])
    case editLabels(clipID: String, previousTitle: String?, previousKeywords: [String])
    /// Text, link or color content before an in-place edit; undo writes it back with `restoreClipContent`.
    case editContent(previous: ClipItem)

    public var summary: String {
        switch self {
        case .deleteClips(let snapshots):
            return snapshots.count == 1 ? "Delete Clip" : "Delete \(snapshots.count) Clips"
        case .editLabels:
            return "Title Edit"
        case .editContent:
            return "Clip Edit"
        }
    }

    var mediaPaths: [String] {
        guard case .deleteClips(let snapshots) = self else { return [] }
        var paths: [String] = []
        for path in snapshots.flatMap(\.mediaPaths) where !paths.contains(path) {
            paths.append(path)
        }
        return paths
    }
}

public enum ClipRestoreError: Error, LocalizedError, Equatable {
    case clipExists
    case pinboardMissing
    case clipMissing

    public var errorDescription: String? {
        switch self {
        case .clipExists: return "The same clip is already in history."
        case .pinboardMissing: return "Its pinboard no longer exists."
        case .clipMissing: return "The clip no longer exists."
        }
    }
}

/// Bounded undo history for drawer deletions and label edits. Not thread-safe; use it from one queue.
///
/// Deleting a clip leaves its media on disk. While an entry is held, its media is retained in the store so
/// pruning cannot remove it; once the entry is dropped, files no clip uses any more are deleted.
public final class ClipUndoManager {
    public static let defaultCapacity = 25

    public let capacity: Int
    private let store: DatabaseStore
    private let mediaDirectory: URL
    private var entries: [ClipUndoEntry] = []

    public init(store: DatabaseStore, capacity: Int = ClipUndoManager.defaultCapacity, mediaDirectory: URL = ClipdeckPaths.mediaDirectory) {
        self.store = store
        self.capacity = max(1, capacity)
        self.mediaDirectory = mediaDirectory
    }

    public var canUndo: Bool { !entries.isEmpty }

    public var lastSummary: String? { entries.last?.summary }

    /// Adds an entry; the oldest entries beyond `capacity` are dropped.
    public func record(_ entry: ClipUndoEntry) {
        store.retainMedia(entry.mediaPaths)
        entries.append(entry)
        while entries.count > capacity {
            discard(entries.removeFirst())
        }
    }

    /// Removes and returns the latest entry. Its media stays retained until `discard(_:)` is called
    /// after the restore attempt, whether or not it succeeded.
    public func pop() -> ClipUndoEntry? {
        entries.popLast()
    }

    public func clear() {
        let dropped = entries
        entries.removeAll()
        dropped.forEach { discard($0) }
    }

    /// Media files of a held entry that would be deleted if it were dropped now: not used by any clip
    /// and not retained by another entry.
    public func discardedMediaPaths(whenDropping entry: ClipUndoEntry) -> [String] {
        entry.mediaPaths.filter { path in
            store.mediaRetainCount(path) <= 1 && (try? store.isMediaPathReferenced(path)) == false
        }
    }

    /// Stops holding an entry that is no longer on the stack and deletes the media only it kept alive.
    /// Returns the deleted paths.
    @discardableResult
    public func discard(_ entry: ClipUndoEntry) -> [String] {
        let candidates = discardedMediaPaths(whenDropping: entry)
        store.releaseMedia(entry.mediaPaths)
        return candidates.filter { store.removeMediaIfUnreferenced($0, mediaDirectory: mediaDirectory) }
    }
}
