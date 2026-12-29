import Foundation
import Security

public struct MCPClientRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var allowWrite: Bool
    public var createdAt: Date
    public var revokedAt: Date?

    public var isActive: Bool { revokedAt == nil }

    public init(id: String = UUID().uuidString, name: String, allowWrite: Bool = false, createdAt: Date = Date(), revokedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.allowWrite = allowWrite
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }
}

public struct MCPAccessSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var allowLegacyUnauthenticated: Bool
    public var clients: [MCPClientRecord]
    public var maxImageBytes: Int

    public init(
        enabled: Bool = true,
        allowLegacyUnauthenticated: Bool = true,
        clients: [MCPClientRecord] = [],
        maxImageBytes: Int = 2_097_152
    ) {
        self.enabled = enabled
        self.allowLegacyUnauthenticated = allowLegacyUnauthenticated
        self.clients = clients
        self.maxImageBytes = maxImageBytes
    }
}

public protocol MCPCredentialStore: Sendable {
    func saveToken(_ token: String, for clientID: String) throws
    func loadToken(for clientID: String) -> String?
    func deleteToken(for clientID: String)
}

public final class InMemoryMCPCredentialStore: MCPCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init() {}

    public func saveToken(_ token: String, for clientID: String) throws {
        lock.lock(); defer { lock.unlock() }
        tokens[clientID] = token
    }

    public func loadToken(for clientID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return tokens[clientID]
    }

    public func deleteToken(for clientID: String) {
        lock.lock(); defer { lock.unlock() }
        tokens.removeValue(forKey: clientID)
    }
}

public final class KeychainMCPCredentialStore: MCPCredentialStore, Sendable {
    private let service: String

    public init(service: String = "io.clipdeck.mcp.clients") {
        self.service = service
    }

    public func saveToken(_ token: String, for clientID: String) throws {
        deleteToken(for: clientID)
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: clientID,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainMCPCredentialStore", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to save MCP credential (OSStatus \(status))"])
        }
    }

    public func loadToken(for clientID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: clientID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else { return nil }
        return str
    }

    public func deleteToken(for clientID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: clientID
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public enum MCPAuthDecision: Equatable, Sendable {
    case allowed(clientName: String, allowWrite: Bool, legacyNotice: String?)
    case denied(reason: String)
}

public enum MCPAccessManager {
    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "cdmcp_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func issueClient(
        name: String,
        allowWrite: Bool,
        settings: inout MCPAccessSettings,
        store: MCPCredentialStore
    ) throws -> (record: MCPClientRecord, token: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "MCP Client" : trimmed
        let record = MCPClientRecord(name: finalName, allowWrite: allowWrite)
        let token = generateToken()
        try store.saveToken(token, for: record.id)
        settings.clients.append(record)
        return (record, token)
    }

    public static func revokeClient(
        id: String,
        settings: inout MCPAccessSettings,
        store: MCPCredentialStore,
        now: Date = Date()
    ) {
        if let idx = settings.clients.firstIndex(where: { $0.id == id }) {
            settings.clients[idx].revokedAt = now
        }
        store.deleteToken(for: id)
    }

    public static func authorize(
        token: String?,
        requiresWrite: Bool,
        settings: MCPAccessSettings,
        store: MCPCredentialStore
    ) -> MCPAuthDecision {
        guard settings.enabled else {
            return .denied(reason: "MCP server is disabled in Clipdeck Settings.")
        }

        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            if requiresWrite {
                return .denied(reason: "Write tools require an authorized MCP client token with write permission.")
            }
            if settings.allowLegacyUnauthenticated {
                return .allowed(
                    clientName: "legacy-unauthenticated",
                    allowWrite: false,
                    legacyNotice: "Unauthenticated MCP access is deprecated; issue a per-client token in Clipdeck Settings -> MCP."
                )
            }
            return .denied(reason: "Missing MCP client token. Create a client token in Clipdeck Settings -> MCP.")
        }

        for client in settings.clients {
            guard client.isActive else { continue }
            if let expected = store.loadToken(for: client.id), constantTimeEquals(trimmed, expected) {
                if requiresWrite && !client.allowWrite {
                    return .denied(reason: "MCP client '\(client.name)' is read-only.")
                }
                return .allowed(clientName: client.name, allowWrite: client.allowWrite, legacyNotice: nil)
            }
        }
        return .denied(reason: "Invalid or revoked MCP client token.")
    }

    public static func clientConfigSnippet(binaryPath: String, token: String) -> String {
        """
        {
          "mcpServers": {
            "clipdeck": {
              "command": "\(binaryPath)",
              "env": {
                "CLIPDECK_MCP_TOKEN": "\(token)"
              }
            }
          }
        }
        """
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }
}
