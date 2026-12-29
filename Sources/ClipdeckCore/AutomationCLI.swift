import Foundation

public enum AutomationError: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case clipNotFound
    case pinboardNotFound(String)
    case lockedTarget(String)
    case noEligibleClip
    case invalidArguments(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: return "Text or URL cannot be empty."
        case .clipNotFound: return "Clip not found or locked."
        case .pinboardNotFound(let name): return "Pinboard '\(name)' not found."
        case .lockedTarget(let msg): return msg
        case .noEligibleClip: return "No eligible non-sensitive clip found."
        case .invalidArguments(let usage): return usage
        }
    }
}

public struct AutomationClipSummary: Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let title: String
    public let textContent: String
    public let sourceAppName: String?

    public init(item: ClipItem) {
        self.id = item.id
        self.kind = item.kind.rawValue
        self.title = item.title
        self.textContent = item.textContent
        self.sourceAppName = item.sourceAppName
    }
}

public final class AutomationService: @unchecked Sendable {
    private let store: DatabaseStore
    private let ignoredBundleIDs: Set<String>

    public init(store: DatabaseStore, ignoredBundleIDs: Set<String> = []) {
        self.store = store
        self.ignoredBundleIDs = ignoredBundleIDs
    }

    public func getRecentClip(index: Int = 0, kind: ClipKind? = nil) throws -> AutomationClipSummary {
        let safeIndex = max(0, index)
        let items = try store.fetchClips(query: ClipQuery(kind: kind, limit: max(20, safeIndex + 20)))
        let eligible = items.filter { item in
            if let bid = item.sourceBundleID, ignoredBundleIDs.contains(bid) { return false }
            if (try? store.isClipInLockedPinboard(id: item.id)) == true { return false }
            if SecretMasker.containsSecret(item.textContent) { return false }
            return true
        }
        guard safeIndex < eligible.count else { throw AutomationError.noEligibleClip }
        return AutomationClipSummary(item: eligible[safeIndex])
    }

    public func addClip(text: String, pinboardName: String? = nil) throws -> AutomationClipSummary {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AutomationError.emptyInput }
        var targetBoard: Pinboard?
        if let boardName = pinboardName?.trimmingCharacters(in: .whitespacesAndNewlines), !boardName.isEmpty {
            let boards = try store.listPinboards()
            guard let found = boards.first(where: { $0.name.caseInsensitiveCompare(boardName) == .orderedSame }) else {
                throw AutomationError.pinboardNotFound(boardName)
            }
            guard !found.isLocked else {
                throw AutomationError.lockedTarget("Cannot add items to locked pinboard '\(found.name)' via automation.")
            }
            targetBoard = found
        }
        let kind = ContentClassifier.classify(text: trimmed).kind
        let clip = ClipItem(kind: kind, contentHash: UUID().uuidString, textContent: trimmed, title: String(trimmed.prefix(80)))
        let saved = try store.insertOrBump(clip)
        if let board = targetBoard {
            try store.assign(clipID: saved.id, toPinboard: board.id)
        }
        return AutomationClipSummary(item: saved)
    }

    public func addClipToPinboard(clipID: String, pinboardName: String) throws {
        guard (try store.getClip(id: clipID)) != nil else { throw AutomationError.clipNotFound }
        if (try? store.isClipInLockedPinboard(id: clipID)) == true {
            throw AutomationError.lockedTarget("Clip belongs to a locked pinboard.")
        }
        let boards = try store.listPinboards()
        guard let board = boards.first(where: { $0.name.caseInsensitiveCompare(pinboardName) == .orderedSame }) else {
            throw AutomationError.pinboardNotFound(pinboardName)
        }
        guard !board.isLocked else {
            throw AutomationError.lockedTarget("Cannot add items to locked pinboard '\(board.name)' via automation.")
        }
        try store.assign(clipID: clipID, toPinboard: board.id)
    }

    public static func runCLI(arguments: [String], service: AutomationService) throws -> String {
        guard let sub = arguments.first else {
            throw AutomationError.invalidArguments("Usage: clipdeck-cli <recent|add|pin> [args]")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        switch sub {
        case "recent":
            var idx = 0
            var kind: ClipKind?
            var i = 1
            while i < arguments.count {
                if arguments[i] == "--index", i + 1 < arguments.count, let v = Int(arguments[i + 1]) {
                    idx = v; i += 2
                } else if arguments[i] == "--kind", i + 1 < arguments.count {
                    kind = ClipKind(rawValue: arguments[i + 1]); i += 2
                } else { i += 1 }
            }
            let summary = try service.getRecentClip(index: idx, kind: kind)
            let data = try encoder.encode(summary)
            return String(data: data, encoding: .utf8) ?? "{}"

        case "add":
            var text: String?
            var board: String?
            var i = 1
            while i < arguments.count {
                if arguments[i] == "--pinboard", i + 1 < arguments.count {
                    board = arguments[i + 1]; i += 2
                } else if text == nil {
                    text = arguments[i]; i += 1
                } else { i += 1 }
            }
            guard let t = text else {
                throw AutomationError.invalidArguments("Usage: clipdeck-cli add <text-or-url> [--pinboard <name>]")
            }
            let summary = try service.addClip(text: t, pinboardName: board)
            let data = try encoder.encode(summary)
            return String(data: data, encoding: .utf8) ?? "{}"

        case "pin":
            guard arguments.count >= 3 else {
                throw AutomationError.invalidArguments("Usage: clipdeck-cli pin <clip-id> <pinboard-name>")
            }
            try service.addClipToPinboard(clipID: arguments[1], pinboardName: arguments[2])
            return #"{"status":"ok"}"#

        default:
            throw AutomationError.invalidArguments("Unknown subcommand '\(sub)'. Use: recent, add, pin")
        }
    }
}
