import Foundation

/// Imports dropped or copied content (files, images, GIFs, URLs, text) into history.
/// Image and GIF files are copied verbatim into durable media storage so they stay
/// grab-ready even if the original file is moved or deleted.
public final class ClipImporter {
    public static let memesPinboardID = "builtin-memes"
    public static let memesPinboardName = "MEMES"

    private let store: DatabaseStore
    private let mediaDirectory: URL
    private let thumbnail: ((Data) -> Data?)?

    public init(store: DatabaseStore, mediaDirectory: URL, thumbnail: ((Data) -> Data?)? = nil) {
        self.store = store
        self.mediaDirectory = mediaDirectory
        self.thumbnail = thumbnail
    }

    public static let snippetsPinboardID = "pb-snippets"
    public static let seededDefaultsKey = "seededDefaultPinboards"

    /// Seeds SNIPPETS and MEMES once. After that, a deleted default pinboard stays deleted.
    public static func seedDefaultPinboards(in store: DatabaseStore) throws {
        if try store.metaValue(seededDefaultsKey) == "1" { return }
        let boards = try store.listPinboards()
        if !boards.contains(where: { $0.id == snippetsPinboardID || $0.name.caseInsensitiveCompare("SNIPPETS") == .orderedSame }) {
            _ = try store.createPinboard(id: snippetsPinboardID, name: "SNIPPETS", colorHex: "#D08770")
        }
        if !boards.contains(where: { $0.id == memesPinboardID || $0.name.caseInsensitiveCompare(memesPinboardName) == .orderedSame }) {
            _ = try store.createPinboard(id: memesPinboardID, name: memesPinboardName, colorHex: "#B48EAD")
        }
        try store.setMetaValue(seededDefaultsKey, "1")
    }

    /// Returns the MEMES pinboard if it still exists. Does not recreate a deleted one.
    @discardableResult
    public static func ensureMemesPinboard(in store: DatabaseStore) throws -> Pinboard? {
        try seedDefaultPinboards(in: store)
        let boards = try store.listPinboards()
        if let existing = boards.first(where: { $0.id == memesPinboardID }) { return existing }
        return boards.first(where: { $0.name.caseInsensitiveCompare(memesPinboardName) == .orderedSame })
    }

    /// Imports file URLs. Image/GIF files become individual image clips; other files
    /// are grouped into one file clip. Returns the stored clips.
    @discardableResult
    public func importFiles(_ urls: [URL], pinboardID: String?, sourceName: String? = nil, sourceBundleID: String? = nil) throws -> [ClipItem] {
        var result: [ClipItem] = []
        var others: [URL] = []
        for url in urls {
            if MediaLibrary.isImageFile(url), let data = try? Data(contentsOf: url) {
                if let clip = try importImageData(data, title: url.lastPathComponent, pinboardID: pinboardID, sourceName: sourceName, sourceBundleID: sourceBundleID) {
                    result.append(clip)
                }
            } else {
                others.append(url)
            }
        }
        if !others.isEmpty {
            let paths = others.map(\.path)
            let first = others[0]
            let totalBytes = others.reduce(0) { acc, url in
                acc + ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
            }
            let item = ClipItem(
                kind: .file,
                contentHash: DatabaseStore.sha256Hex("files:\(paths.joined(separator: "|"))"),
                textContent: paths.joined(separator: "\n"),
                title: others.count == 1 ? first.lastPathComponent : "\(first.lastPathComponent) +\(others.count - 1)",
                subtitle: first.deletingLastPathComponent().path,
                filePaths: paths,
                sourceAppName: sourceName,
                sourceBundleID: sourceBundleID,
                byteSize: totalBytes
            )
            let saved = try store.insertOrBump(item)
            try assign(saved, to: pinboardID)
            result.append(saved)
        }
        return result
    }

    /// Stores raw image bytes (PNG/JPEG/GIF/WebP/...) verbatim as an image clip.
    @discardableResult
    public func importImageData(_ data: Data, title: String? = nil, pinboardID: String?, sourceName: String? = nil, sourceBundleID: String? = nil, forceNew: Bool = false) throws -> ClipItem? {
        let format = MediaFormat.detect(data)
        guard format.isImage else { return nil }
        let stored = try MediaLibrary.store(data: data, in: mediaDirectory, thumbnail: thumbnail)
        let label = format == .gif ? "GIF" : "Image"
        let name = title ?? label
        let item = ClipItem(
            kind: .image,
            contentHash: forceNew ? DatabaseStore.sha256Hex("\(stored.contentHash):\(UUID().uuidString)") : stored.contentHash,
            textContent: name,
            title: name,
            subtitle: "\(format.fileExtension.uppercased()) · \(ClipItem.formatBytes(data.count))",
            imagePath: stored.imagePath,
            thumbnailPath: stored.thumbnailPath,
            sourceAppName: sourceName,
            sourceBundleID: sourceBundleID,
            byteSize: data.count
        )
        let saved = try store.insertOrBump(item)
        try assign(saved, to: pinboardID)
        return saved
    }

    @discardableResult
    public func importText(_ text: String, pinboardID: String?, sourceName: String? = nil) throws -> ClipItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let c = ContentClassifier.classify(text: text)
        let item = ClipItem(
            kind: c.kind,
            contentHash: DatabaseStore.sha256Hex("text:\(text)"),
            textContent: text,
            title: c.title,
            subtitle: c.subtitle,
            urlHost: c.urlHost,
            codeLanguage: c.codeLanguage,
            colorHex: c.colorHex,
            sourceAppName: sourceName,
            byteSize: text.utf8.count
        )
        let saved = try store.insertOrBump(item)
        try assign(saved, to: pinboardID)
        return saved
    }

    private func assign(_ clip: ClipItem, to pinboardID: String?) throws {
        guard let pinboardID else { return }
        try store.assign(clipID: clip.id, toPinboard: pinboardID)
    }
}
