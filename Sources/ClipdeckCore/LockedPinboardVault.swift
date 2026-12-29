import CryptoKit
import Foundation
import Security

/// Encrypted payload stored for clips inside locked pinboards (#21b).
public struct LockedClipPayload: Codable, Equatable, Sendable {
    public let textContent: String
    public let title: String
    public let subtitle: String
    public let ocrText: String?
    public let customTitle: String?
    public let keywords: [String]
    public let imagePath: String?
    public let thumbnailPath: String?

    public init(
        textContent: String,
        title: String,
        subtitle: String,
        ocrText: String?,
        customTitle: String?,
        keywords: [String],
        imagePath: String?,
        thumbnailPath: String?
    ) {
        self.textContent = textContent
        self.title = title
        self.subtitle = subtitle
        self.ocrText = ocrText
        self.customTitle = customTitle
        self.keywords = keywords
        self.imagePath = imagePath
        self.thumbnailPath = thumbnailPath
    }
}

public enum LockedPinboardAddAction: Equatable, Sendable {
    /// Copies the item into the locked pinboard and leaves the original visible in history.
    case copy
    /// Moves the item into the locked pinboard, encrypting content/media and removing plaintext from history.
    case move
}

public enum LockedPinboardCrypto {
    public static func generateKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    public static func encrypt(_ data: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(data, using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "LockedPinboardCrypto", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to seal payload"])
        }
        return combined
    }

    public static func decrypt(_ combined: Data, using key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }

    public static func encryptPayload(_ payload: LockedClipPayload, using key: SymmetricKey) throws -> Data {
        let json = try JSONEncoder().encode(payload)
        return try encrypt(json, using: key)
    }

    public static func decryptPayload(_ data: Data, using key: SymmetricKey) throws -> LockedClipPayload {
        let json = try decrypt(data, using: key)
        return try JSONDecoder().decode(LockedClipPayload.self, from: json)
    }
}

/// Manages Keychain storage for the locked-pinboard symmetric key (#21b).
public enum KeychainVaultKeyStore {
    private static let service = "io.clipdeck.locked-pinboards"
    private static let account = "master-key-v1"

    public static func loadOrCreateKey() throws -> SymmetricKey {
        if let existing = readKey() { return existing }
        let key = LockedPinboardCrypto.generateKey()
        let raw = key.withUnsafeBytes { Data($0) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: raw,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainVaultKeyStore", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Could not store vault key in Keychain (\(status))"])
        }
        return key
    }

    public static func readKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }
}

/// Tracks unlocked pinboards in memory with 3-minute idle auto-lock and immediate relock on sleep/screen lock (#21a).
public final class LockedPinboardSession {
    public static let defaultAutoLockInterval: TimeInterval = 180
    public private(set) var unlockedPinboardIDs: Set<String> = []
    public private(set) var decryptedCache: [String: ClipItem] = [:]
    public private(set) var drawerLeftAt: Date?
    public let autoLockInterval: TimeInterval
    public var onRelocked: (() -> Void)?

    public init(autoLockInterval: TimeInterval = LockedPinboardSession.defaultAutoLockInterval) {
        self.autoLockInterval = autoLockInterval
    }

    public func unlock(pinboardID: String) {
        unlockedPinboardIDs.insert(pinboardID)
        drawerLeftAt = nil
    }

    public func isUnlocked(_ pinboardID: String) -> Bool {
        unlockedPinboardIDs.contains(pinboardID)
    }

    public func cacheDecrypted(_ clip: ClipItem) {
        decryptedCache[clip.id] = clip
    }

    public func markDrawerLeft(at now: Date = Date()) {
        guard !unlockedPinboardIDs.isEmpty else { return }
        drawerLeftAt = now
    }

    public func markDrawerEntered() {
        drawerLeftAt = nil
    }

    /// Relocks if 3 minutes have elapsed since leaving the drawer.
    @discardableResult
    public func checkAutoLock(now: Date = Date()) -> Bool {
        guard !unlockedPinboardIDs.isEmpty, let leftAt = drawerLeftAt else { return false }
        if now.timeIntervalSince(leftAt) >= autoLockInterval {
            lockAll()
            return true
        }
        return false
    }

    /// Immediately locks all pinboards and wipes decrypted in-memory caches (sleep, screen lock, manual ⌃⌥⌘L).
    public func lockAll() {
        let hadUnlocked = !unlockedPinboardIDs.isEmpty || !decryptedCache.isEmpty
        unlockedPinboardIDs.removeAll()
        decryptedCache.removeAll()
        drawerLeftAt = nil
        if hadUnlocked { onRelocked?() }
    }
}
