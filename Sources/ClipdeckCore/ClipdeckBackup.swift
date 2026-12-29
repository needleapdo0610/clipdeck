import CryptoKit
import Foundation

public enum BackupError: Error, LocalizedError, Equatable {
    case invalidArchive
    case unsupportedVersion
    case wrongPassword
    case unsafePath(String)
    case ioFailed(String)
    case databaseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: return "The file is not a Clipdeck backup or is damaged."
        case .unsupportedVersion: return "This backup was made by a newer version of Clipdeck."
        case .wrongPassword: return "The password is missing or incorrect."
        case .unsafePath(let name): return "The backup contains an unsafe file name: \(name)"
        case .ioFailed(let message): return "Could not read or write the backup: \(message)"
        case .databaseFailed(let message): return "Database error: \(message)"
        }
    }
}

public struct BackupSummary: Equatable, Sendable {
    public let clipsCount: Int
    public let pinboardsCount: Int
    public let mediaFilesCount: Int
    public let encrypted: Bool

    public init(clipsCount: Int, pinboardsCount: Int, mediaFilesCount: Int, encrypted: Bool) {
        self.clipsCount = clipsCount
        self.pinboardsCount = pinboardsCount
        self.mediaFilesCount = mediaFilesCount
        self.encrypted = encrypted
    }
}

/// Single-file backup of the database and the media files it uses.
///
/// Layout: "CLPDK1", a version byte, a flags byte (bit 0: encrypted), then for encrypted archives a
/// 32-byte salt and the AES-GCM combined box (nonce + ciphertext + tag); otherwise the payload itself.
/// The payload is a binary property list holding a SQLite snapshot and the media files by file name.
public enum ClipdeckBackup {
    public static let fileExtension = "clipdeckbackup"
    static let magic = Data("CLPDK1".utf8)
    static let formatVersion: UInt8 = 1
    static let encryptedFlag: UInt8 = 1
    static let saltLength = 32
    static let keyDerivationRounds = 100_000

    struct Payload: Codable, Equatable {
        struct MediaFile: Codable, Equatable {
            let name: String
            let data: Data
        }
        var database: Data
        var media: [MediaFile]
    }

    // MARK: Export

    /// Writes a backup of every clip, pinboard and referenced media file. An empty password means no encryption.
    @discardableResult
    public static func exportArchive(
        from store: DatabaseStore,
        mediaDirectory: URL = ClipdeckPaths.mediaDirectory,
        to destinationURL: URL,
        password: String? = nil
    ) throws -> BackupSummary {
        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let snapshotURL = scratch.appendingPathComponent("snapshot.sqlite")
        let rows: [(item: ClipItem, inHistory: Bool)]
        let pinboardsCount: Int
        do {
            try store.writeSnapshot(to: snapshotURL)
            rows = try store.allClipRows()
            pinboardsCount = try store.listPinboards().count
        } catch {
            throw BackupError.databaseFailed(error.localizedDescription)
        }

        var media: [Payload.MediaFile] = []
        var names = Set<String>()
        for path in rows.flatMap({ [$0.item.imagePath, $0.item.thumbnailPath] }).compactMap({ $0 }) {
            let name = (path as NSString).lastPathComponent
            guard !names.contains(name), isSafeRelativePath(name),
                  DatabaseStore.isFile(path, inside: mediaDirectory),
                  let data = FileManager.default.contents(atPath: path) else { continue }
            names.insert(name)
            media.append(.init(name: name, data: data))
        }

        let database: Data
        do {
            database = try Data(contentsOf: snapshotURL)
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }
        let archive = try pack(Payload(database: database, media: media), password: password)
        do {
            try archive.write(to: destinationURL, options: .atomic)
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }
        return BackupSummary(clipsCount: rows.count, pinboardsCount: pinboardsCount, mediaFilesCount: media.count, encrypted: isEncrypting(password))
    }

    // MARK: Import

    /// Adds the backup's pinboards, clips and media to `store` without overwriting anything.
    /// The summary counts only what was added: new clips, newly created pinboards and copied media files.
    @discardableResult
    public static func importArchive(
        from archiveURL: URL,
        into store: DatabaseStore,
        mediaDirectory: URL = ClipdeckPaths.mediaDirectory,
        password: String? = nil
    ) throws -> BackupSummary {
        let archive: Data
        do {
            archive = try Data(contentsOf: archiveURL)
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }
        let (payload, encrypted) = try unpack(archive, password: password)
        for file in payload.media where !isSafeRelativePath(file.name) {
            throw BackupError.unsafePath(file.name)
        }

        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let snapshotURL = scratch.appendingPathComponent("snapshot.sqlite")
        let pinboards: [Pinboard]
        let rows: [(item: ClipItem, inHistory: Bool)]
        let links: [(pinboardID: String, clipID: String, pinnedAt: Date)]
        do {
            try payload.database.write(to: snapshotURL)
            let snapshot = try DatabaseStore(path: snapshotURL.path, readOnly: true)
            pinboards = try snapshot.listPinboards()
            rows = try snapshot.allClipRows()
            links = try snapshot.allPinboardItems()
        } catch {
            throw BackupError.invalidArchive
        }

        var copied = 0
        do {
            try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
            for file in payload.media {
                let destination = mediaDirectory.appendingPathComponent(file.name)
                guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
                try file.data.write(to: destination, options: .withoutOverwriting)
                copied += 1
            }
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }

        let included = Set(payload.media.map(\.name))
        let relocated = rows.map { (item: relocate($0.item, to: mediaDirectory, included: included), inHistory: $0.inHistory) }
        do {
            let merged = try store.mergeImported(pinboards: pinboards, clips: relocated, pinboardItems: links)
            return BackupSummary(clipsCount: merged.clips, pinboardsCount: merged.pinboards, mediaFilesCount: copied, encrypted: encrypted)
        } catch {
            throw BackupError.databaseFailed(error.localizedDescription)
        }
    }

    /// True when the archive needs a password. Throws for files that are not Clipdeck backups.
    public static func isEncryptedArchive(at url: URL) throws -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw BackupError.ioFailed(url.lastPathComponent) }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: magic.count + 2)) ?? Data()
        guard header.count == magic.count + 2, header.prefix(magic.count) == magic else { throw BackupError.invalidArchive }
        return header[header.startIndex + magic.count + 1] & encryptedFlag != 0
    }

    /// A media file name is safe when it is a single, non-empty file name with no parent references,
    /// separators or NUL bytes.
    public static func isSafeRelativePath(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && !name.contains("\0")
    }

    // MARK: Archive encoding

    static func pack(_ payload: Payload, password: String?) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body: Data
        do {
            body = try encoder.encode(payload)
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }
        var archive = magic
        archive.append(formatVersion)
        guard let password, isEncrypting(password) else {
            archive.append(0)
            archive.append(body)
            return archive
        }
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let key = deriveKey(password: password, salt: salt)
        guard let sealed = try? AES.GCM.seal(body, using: key).combined else {
            throw BackupError.ioFailed("encryption failed")
        }
        archive.append(encryptedFlag)
        archive.append(salt)
        archive.append(sealed)
        return archive
    }

    static func unpack(_ archive: Data, password: String?) throws -> (payload: Payload, encrypted: Bool) {
        let bytes = Data(archive)
        let headerLength = magic.count + 2
        guard bytes.count >= headerLength, bytes.prefix(magic.count) == magic else { throw BackupError.invalidArchive }
        guard bytes[magic.count] == formatVersion else { throw BackupError.unsupportedVersion }
        let encrypted = bytes[magic.count + 1] & encryptedFlag != 0
        var body = bytes.dropFirst(headerLength)

        if encrypted {
            // Salt, then at least a 12-byte nonce and a 16-byte tag.
            guard body.count >= saltLength + 28 else { throw BackupError.invalidArchive }
            guard let password, isEncrypting(password) else { throw BackupError.wrongPassword }
            let salt = Data(body.prefix(saltLength))
            guard let box = try? AES.GCM.SealedBox(combined: Data(body.dropFirst(saltLength))) else {
                throw BackupError.invalidArchive
            }
            // GCM cannot tell a wrong key from altered ciphertext; both are reported as a wrong password.
            guard let opened = try? AES.GCM.open(box, using: deriveKey(password: password, salt: salt)) else {
                throw BackupError.wrongPassword
            }
            body = opened
        }

        guard let payload = try? PropertyListDecoder().decode(Payload.self, from: Data(body)) else {
            throw BackupError.invalidArchive
        }
        return (payload, encrypted)
    }

    /// PBKDF2-HMAC-SHA256 producing one 32-byte block.
    static func deriveKey(password: String, salt: Data, rounds: Int = keyDerivationRounds) -> SymmetricKey {
        let passwordKey = SymmetricKey(data: Data(password.utf8))
        var block = salt
        block.append(contentsOf: [0, 0, 0, 1])
        var u = Array(HMAC<SHA256>.authenticationCode(for: block, using: passwordKey))
        var derived = u
        for _ in 1..<max(1, rounds) {
            u = Array(HMAC<SHA256>.authenticationCode(for: u, using: passwordKey))
            for index in derived.indices { derived[index] ^= u[index] }
        }
        return SymmetricKey(data: derived)
    }

    private static func isEncrypting(_ password: String?) -> Bool {
        !(password ?? "").isEmpty
    }

    private static func makeScratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-backup-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw BackupError.ioFailed(error.localizedDescription)
        }
        return url
    }

    /// Points image and thumbnail paths at the copies in `mediaDirectory`; other paths are kept as stored.
    private static func relocate(_ item: ClipItem, to mediaDirectory: URL, included: Set<String>) -> ClipItem {
        func local(_ path: String?) -> String? {
            guard let path else { return nil }
            let name = (path as NSString).lastPathComponent
            return included.contains(name) ? mediaDirectory.appendingPathComponent(name).path : path
        }
        return ClipItem(
            id: item.id,
            kind: item.kind,
            contentHash: item.contentHash,
            textContent: item.textContent,
            title: item.title,
            subtitle: item.subtitle,
            urlHost: item.urlHost,
            codeLanguage: item.codeLanguage,
            colorHex: item.colorHex,
            imagePath: local(item.imagePath),
            thumbnailPath: local(item.thumbnailPath),
            filePaths: item.filePaths,
            ocrText: item.ocrText,
            sourceAppName: item.sourceAppName,
            sourceBundleID: item.sourceBundleID,
            byteSize: item.byteSize,
            createdAt: item.createdAt,
            updatedAt: item.updatedAt,
            useCount: item.useCount,
            pinboardIDs: item.pinboardIDs,
            customTitle: item.customTitle,
            keywords: item.keywords
        )
    }
}
