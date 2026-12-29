import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum WritingAction: String, CaseIterable, Sendable {
    case proofread
    case rewrite
    case friendly
    case professional
    case concise

    public var title: String {
        switch self {
        case .proofread: return "Proofread"
        case .rewrite: return "Rewrite"
        case .friendly: return "Friendly Tone"
        case .professional: return "Professional Tone"
        case .concise: return "Make Concise"
        }
    }

    public var systemPrompt: String {
        switch self {
        case .proofread: return "Fix spelling, grammar, and punctuation while preserving the original meaning and language. Return only the corrected text."
        case .rewrite: return "Rewrite the text for clarity and flow while preserving the original meaning and language. Return only the rewritten text."
        case .friendly: return "Rewrite the text in a warm, friendly tone while preserving the meaning and language. Return only the rewritten text."
        case .professional: return "Rewrite the text in a clear, professional tone while preserving the meaning and language. Return only the rewritten text."
        case .concise: return "Make the text more concise while preserving all key facts and the original language. Return only the revised text."
        }
    }
}

public enum WritingAvailability: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

public enum WritingError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case emptyInput
    case cancelled
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return reason
        case .emptyInput: return "There is no text to process."
        case .cancelled: return "Writing request was cancelled."
        case .timedOut: return "Writing request timed out."
        case .failed(let msg): return msg
        }
    }
}

public protocol WritingEngine: Sendable {
    func availability() -> WritingAvailability
    func transform(_ text: String, action: WritingAction) async throws -> String
}

public final class OnDeviceWritingEngine: WritingEngine, Sendable {
    public init() {}

    public func availability() -> WritingAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                return .unavailable(reason: "Apple Intelligence is unavailable (\(reason)).")
            }
        }
        #endif
        return .unavailable(reason: "Apple Intelligence on-device writing requires macOS 26+ with Apple Intelligence enabled.")
    }

    public func transform(_ text: String, action: WritingAction) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WritingError.emptyInput }
        if case .unavailable(let reason) = availability() {
            throw WritingError.unavailable(reason)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            try Task.checkCancellation()
            let session = LanguageModelSession(instructions: action.systemPrompt)
            let response = try await session.respond(to: text)
            try Task.checkCancellation()
            return response.content
        }
        #endif
        throw WritingError.unavailable("Apple Intelligence is not available on this Mac.")
    }
}

public struct WritingRunner: Sendable {
    public let engine: WritingEngine
    public let timeoutSeconds: TimeInterval

    public init(engine: WritingEngine, timeoutSeconds: TimeInterval = 15) {
        self.engine = engine
        self.timeoutSeconds = timeoutSeconds
    }

    public func run(_ text: String, action: WritingAction) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WritingError.emptyInput }
        if case .unavailable(let reason) = engine.availability() {
            throw WritingError.unavailable(reason)
        }
        let engine = self.engine
        let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await engine.transform(text, action: action)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw WritingError.timedOut
            }
            do {
                guard let result = try await group.next() else {
                    throw WritingError.cancelled
                }
                group.cancelAll()
                return result
            } catch is CancellationError {
                group.cancelAll()
                throw WritingError.cancelled
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }
}

public struct ActiveWindowContext: Equatable, Sendable {
    public var appBundleID: String?
    public var appName: String?
    public var windowTitle: String?
    public var isPasswordField: Bool
    public var extractedText: String?

    public init(
        appBundleID: String? = nil,
        appName: String? = nil,
        windowTitle: String? = nil,
        isPasswordField: Bool = false,
        extractedText: String? = nil
    ) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.isPasswordField = isPasswordField
        self.extractedText = extractedText
    }
}

public enum ContextSuggestionResult: Equatable, Sendable {
    case suggestions([ClipItem])
    case excluded(reason: String)
}

public enum ContextSuggestionRanker {
    public static func rank(
        candidates: [ClipItem],
        context: ActiveWindowContext,
        ignoredBundleIDs: Set<String>,
        lockedClipIDs: Set<String> = [],
        limit: Int = 8,
        now: Date = Date()
    ) -> ContextSuggestionResult {
        if context.isPasswordField {
            return .excluded(reason: "Suggestions paused for password fields.")
        }
        if let bid = context.appBundleID, ignoredBundleIDs.contains(bid) {
            return .excluded(reason: "Suggestions paused for excluded app.")
        }

        let contextTokens = tokenize([context.appName, context.windowTitle, context.extractedText].compactMap { $0 }.joined(separator: " "))
        let filtered = candidates.filter { item in
            if lockedClipIDs.contains(item.id) { return false }
            if let bid = item.sourceBundleID, ignoredBundleIDs.contains(bid) { return false }
            return true
        }

        let scored: [(ClipItem, Double)] = filtered.map { item in
            var score = 0.0
            let hay = tokenize([item.title, item.displayCustomTitle, item.textContent, item.ocrText, item.urlHost, item.sourceAppName, item.keywords.joined(separator: " ")].compactMap { $0 }.joined(separator: " "))
            if !contextTokens.isEmpty {
                let overlap = contextTokens.intersection(hay).count
                score += Double(overlap) * 10.0
            }
            if let ctxApp = context.appBundleID, let src = item.sourceBundleID, ctxApp == src {
                score += 6.0
            }
            let ageHours = max(0, now.timeIntervalSince(item.updatedAt) / 3600.0)
            score += max(0, 5.0 - min(ageHours, 48.0) * 0.1)
            score += min(Double(item.useCount) * 0.5, 4.0)
            return (item, score)
        }

        let ranked = scored
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                return a.0.updatedAt > b.0.updatedAt
            }
            .prefix(max(1, limit))
            .map { $0.0 }
        return .suggestions(Array(ranked))
    }

    private static func tokenize(_ text: String) -> Set<String> {
        let lowered = text.lowercased()
        let parts = lowered.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(parts.filter { $0.count >= 2 })
    }
}
