import AppKit
import ClipdeckCore
import Translation

enum TranslationFailure: Error {
    case languagePackMissing(String, String)
    case unavailable
    case message(String)
}

/// Apple's on-device Translation framework. Nothing leaves the Mac.
struct OnDeviceTranslator: SegmentTranslator {
    func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        guard #available(macOS 26.0, *) else { throw TranslationFailure.unavailable }
        let s = Locale.Language(identifier: source), t = Locale.Language(identifier: target)
        let status = await LanguageAvailability().status(from: s, to: t)
        guard status != .unsupported else { throw TranslationFailure.message("This language pair is not supported") }
        guard status == .installed else { throw TranslationFailure.languagePackMissing(source, target) }
        let session = TranslationSession(installedSource: s, target: t)
        let requests = segments.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        var out = segments
        for try await response in session.translate(batch: requests) {
            if let id = response.clientIdentifier, let i = Int(id), i < out.count { out[i] = response.targetText }
        }
        return out
    }

    /// Translates rich line bodies, keeping bold, links and other attributes where the framework can.
    @available(macOS 26.4, *)
    func translate(_ segments: [AttributedString], from source: String, to target: String) async throws -> [AttributedString] {
        let session = TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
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
