import AppKit
import ClipdeckCore
import Translation

enum TranslationFailure: Error {
    case languagePackMissing(String, String)
    case unavailable
    case message(String)
}

/// Keeps one prepared on-device session per language pair, so each translation skips session setup.
@available(macOS 26.0, *)
@MainActor
final class OnDeviceSessions {
    static let shared = OnDeviceSessions()
    private let cache = PairCache<TranslationSession>()
    private var checked: [String: Date] = [:]

    var creations: Int { cache.creations }

    func session(source: String, target: String) -> TranslationSession {
        cache.value(source: source, target: target) {
            TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
        }
    }

    /// Throws when the pair cannot be translated on this Mac. A successful check is remembered for a minute.
    func ensureInstalled(source: String, target: String) async throws {
        let key = source + ">" + target
        if let at = checked[key], Date().timeIntervalSince(at) < 60 { return }
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target))
        guard status != .unsupported else { throw TranslationFailure.message("This language pair is not supported") }
        guard status == .installed else { throw TranslationFailure.languagePackMissing(source, target) }
        checked[key] = Date()
    }

    /// Creates and prepares sessions for both directions of the configured pair.
    func prewarm(settings: TranslationSettings) {
        checked.removeAll()
        let pairs = [(settings.languageA, settings.languageB), (settings.languageB, settings.languageA)]
        Task { @MainActor in
            for (s, t) in pairs {
                guard (try? await ensureInstalled(source: s, target: t)) != nil else { continue }
                try? await session(source: s, target: t).prepareTranslation()
            }
        }
    }
}

/// Apple's on-device Translation framework. Nothing leaves the Mac.
struct OnDeviceTranslator: SegmentTranslator {

    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        try await translate(segments, from: source, to: target, progress: nil)
    }

    func translate(_ segments: [String], from source: String, to target: String, progress: SegmentProgress?) async throws -> [String] {
        guard #available(macOS 26.0, *) else { throw TranslationFailure.unavailable }
        guard !segments.isEmpty else { return [] }
        return try await run(segments, from: source, to: target, progress: progress)
    }

    @available(macOS 26.0, *)
    @MainActor
    private func run(_ segments: [String], from source: String, to target: String, progress: SegmentProgress?) async throws -> [String] {
        let store = OnDeviceSessions.shared
        try await store.ensureInstalled(source: source, target: target)
        let session = store.session(source: source, target: target)
        // Blank segments make the framework fail the whole batch with "nothing to translate".
        let live = segments.indices.filter { !segments[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let requests = live.map { TranslationSession.Request(sourceText: segments[$0], clientIdentifier: String($0)) }
        var out = segments
        guard !requests.isEmpty else { return out }
        do {
            for try await response in session.translate(batch: requests) {
                if let id = response.clientIdentifier, let i = Int(id), i < out.count {
                    out[i] = response.targetText
                    progress?(i, response.targetText)
                }
            }
        } catch let error as TranslationError where TranslationError.notInstalled ~= error {
            throw TranslationFailure.languagePackMissing(source, target)
        }
        return out
    }

    /// Translates rich line bodies, keeping bold, links and other attributes where the framework can.
    @available(macOS 26.4, *)
    @MainActor
    func translate(_ segments: [AttributedString], from source: String, to target: String) async throws -> [AttributedString] {
        let store = OnDeviceSessions.shared
        try await store.ensureInstalled(source: source, target: target)
        let session = store.session(source: source, target: target)
        let requests = segments.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        var out = segments
        for try await response in session.translate(batch: requests) {
            if let id = response.clientIdentifier, let i = Int(id), i < out.count {
                out[i] = response.attributedTargetText ?? AttributedString(response.targetText)
            }
        }
        return out
    }
}

/// API keys live only in the Keychain.
enum TranslationKeychain {
    static let service = "io.clipdeck.translation"

    static func read(_ engine: TranslationEngine) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: engine.rawValue, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ key: String, for engine: TranslationEngine) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: engine.rawValue]
        if key.isEmpty { SecItemDelete(base as CFDictionary); return true }
        let data = Data(key.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
