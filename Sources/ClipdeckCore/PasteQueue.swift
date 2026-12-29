import Foundation

/// A single entry in the sequential paste queue.
public struct PasteQueueEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let clip: ClipItem

    public init(id: String = UUID().uuidString, clip: ClipItem) {
        self.id = id
        self.clip = clip
    }

    public var previewTitle: String {
        if let custom = clip.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let t = clip.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        return clip.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// State of the paste-queue ⌘V event tap.
public enum PasteQueueInterceptionState: Equatable, Sendable {
    case inactive
    case active
    case permissionDenied
    case tapDisabled
}

/// Pure in-memory sequential paste queue (#28, #29).
/// Collects new copies only while active, supports reordering, reverse, removal,
/// double-click paste of a specific item, drag-out removal, Paste All, plain-text toggle, and undo.
public final class PasteQueue {
    public private(set) var isActive: Bool = false
    public var plainTextMode: Bool = false
    public private(set) var items: [PasteQueueEntry] = []
    public private(set) var interceptionState: PasteQueueInterceptionState = .inactive

    private var undoStack: [[PasteQueueEntry]] = []
    private let maxUndoDepth: Int

    public init(maxUndoDepth: Int = 25) {
        self.maxUndoDepth = max(1, maxUndoDepth)
    }

    public var shouldInterceptPaste: Bool {
        isActive && !items.isEmpty
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public func start() {
        isActive = true
        updateInterceptionStateForQueue()
    }

    public func stop() {
        isActive = false
        items.removeAll()
        undoStack.removeAll()
        interceptionState = .inactive
    }

    /// Appends a newly copied clip only when the queue is active and privacy filters allow it.
    @discardableResult
    public func enqueueCaptured(_ clip: ClipItem, privacyAllowed: Bool = true) -> PasteQueueEntry? {
        guard isActive, privacyAllowed else { return nil }
        pushUndoSnapshot()
        let entry = PasteQueueEntry(clip: clip)
        items.append(entry)
        updateInterceptionStateForQueue()
        return entry
    }

    /// Starts the queue (if not active) and appends items from the drawer or drag-and-drop.
    @discardableResult
    public func enqueueFromDrawer(_ clips: [ClipItem]) -> [PasteQueueEntry] {
        guard !clips.isEmpty else { return [] }
        if !isActive { isActive = true }
        pushUndoSnapshot()
        let added = clips.map { PasteQueueEntry(clip: $0) }
        items.append(contentsOf: added)
        updateInterceptionStateForQueue()
        return added
    }

    /// Pops the next item in FIFO order for sequential ⌘V pasting.
    @discardableResult
    public func dequeueNext() -> PasteQueueEntry? {
        guard isActive, !items.isEmpty else { return nil }
        pushUndoSnapshot()
        let first = items.removeFirst()
        updateInterceptionStateForQueue()
        return first
    }

    /// Removes and returns a specific entry (double-click to paste or dragged out of the queue).
    @discardableResult
    public func dequeue(entryID: String) -> PasteQueueEntry? {
        guard let idx = items.firstIndex(where: { $0.id == entryID }) else { return nil }
        pushUndoSnapshot()
        let removed = items.remove(at: idx)
        updateInterceptionStateForQueue()
        return removed
    }

    @discardableResult
    public func remove(entryID: String) -> Bool {
        dequeue(entryID: entryID) != nil
    }

    /// Reorders an entry from one index to another.
    @discardableResult
    public func move(fromIndex: Int, toIndex: Int) -> Bool {
        guard items.indices.contains(fromIndex), items.indices.contains(toIndex), fromIndex != toIndex else {
            return false
        }
        pushUndoSnapshot()
        let moved = items.remove(at: fromIndex)
        items.insert(moved, at: toIndex)
        return true
    }

    public func reverse() {
        guard items.count > 1 else { return }
        pushUndoSnapshot()
        items.reverse()
    }

    /// Produces a BulkPastePlan for all queued items using the current plain-text mode.
    public func pasteAllPlan() -> BulkPastePlan {
        BulkPastePlanner.plan(for: items.map(\.clip))
    }

    /// Clears all items after Paste All succeeds, keeping an undo snapshot.
    public func markAllPasted() {
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        items.removeAll()
        updateInterceptionStateForQueue()
    }

    @discardableResult
    public func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        items = previous
        updateInterceptionStateForQueue()
        return true
    }

    public func setInterceptionState(_ state: PasteQueueInterceptionState) {
        interceptionState = state
    }

    private func pushUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
    }

    private func updateInterceptionStateForQueue() {
        if !shouldInterceptPaste {
            if interceptionState == .active {
                interceptionState = .inactive
            }
        }
    }
}
