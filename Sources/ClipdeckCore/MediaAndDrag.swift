import Foundation

/// Detected image container format, based on magic bytes (never the file extension alone).
public enum MediaFormat: String, Equatable, Sendable {
    case png
    case jpeg
    case gif
    case webp
    case tiff
    case heic
    case unknown

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .gif: return "gif"
        case .webp: return "webp"
        case .tiff: return "tiff"
        case .heic: return "heic"
        case .unknown: return "bin"
        }
    }

    public var mimeType: String {
        switch self {
        case .png: return "image/png"
        case .jpeg: return "image/jpeg"
        case .gif: return "image/gif"
        case .webp: return "image/webp"
        case .tiff: return "image/tiff"
        case .heic: return "image/heic"
        case .unknown: return "application/octet-stream"
        }
    }

    /// Pasteboard UTI used when handing the raw bytes to other apps.
    public var pasteboardType: String {
        switch self {
        case .png: return "public.png"
        case .jpeg: return "public.jpeg"
        case .gif: return "com.compuserve.gif"
        case .webp: return "org.webmproject.webp"
        case .tiff: return "public.tiff"
        case .heic: return "public.heic"
        case .unknown: return "public.data"
        }
    }

    public var isImage: Bool { self != .unknown }

    public static func detect(_ data: Data) -> MediaFormat {
        let b = [UInt8](data.prefix(16))
        if b.count >= 6, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 { return .gif }
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return .png }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return .webp }
        if b.count >= 4, (b[0] == 0x49 && b[1] == 0x49 && b[2] == 0x2A && b[3] == 0x00) ||
            (b[0] == 0x4D && b[1] == 0x4D && b[2] == 0x00 && b[3] == 0x2A) { return .tiff }
        if b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii) ?? ""
            if ["heic", "heix", "mif1", "hevc"].contains(brand) { return .heic }
        }
        return .unknown
    }

    public static func detect(fileAt url: URL) -> MediaFormat {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        return detect(head)
    }

    /// Counts image frames in a GIF by walking its block structure.
    public static func gifFrameCount(_ data: Data) -> Int {
        let b = [UInt8](data)
        guard detect(data) == .gif, b.count > 13 else { return 0 }
        let packed = b[10]
        var i = 13
        if packed & 0x80 != 0 { i += 3 * (1 << ((packed & 0x07) + 1)) }
        var frames = 0
        func skipSubBlocks() {
            while i < b.count {
                let size = Int(b[i]); i += 1
                if size == 0 { break }
                i += size
            }
        }
        while i < b.count {
            let marker = b[i]; i += 1
            switch marker {
            case 0x3B: return frames
            case 0x21:
                i += 1 // extension label
                skipSubBlocks()
            case 0x2C:
                guard i + 9 <= b.count else { return frames }
                let localPacked = b[i + 8]
                i += 9
                if localPacked & 0x80 != 0 { i += 3 * (1 << ((localPacked & 0x07) + 1)) }
                i += 1 // LZW minimum code size
                skipSubBlocks()
                frames += 1
            default:
                return frames
            }
        }
        return frames
    }
}

public extension ClipItem {
    /// True when this clip is backed by a stored GIF file (animation preserved).
    var isGIF: Bool {
        guard kind == .image, let path = imagePath else { return false }
        return (path as NSString).pathExtension.lowercased() == "gif"
    }

    var mediaFormat: MediaFormat? {
        guard kind == .image, let path = imagePath else { return nil }
        switch (path as NSString).pathExtension.lowercased() {
        case "gif": return .gif
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "webp": return .webp
        case "tif", "tiff": return .tiff
        case "heic": return .heic
        default: return .unknown
        }
    }
}

/// Durable on-disk storage for images and GIFs. Original bytes are written verbatim,
/// so animated GIFs are never flattened into static PNGs.
public enum MediaLibrary {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "tif", "tiff", "heic", "bmp"]

    public static func isImageFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return false }
        return MediaFormat.detect(fileAt: url).isImage
    }

    public struct StoredMedia: Equatable, Sendable {
        public let imagePath: String
        public let thumbnailPath: String
        public let format: MediaFormat
        public let contentHash: String
        public let byteSize: Int
    }

    /// Writes data verbatim into the media directory, named by content hash and detected extension.
    /// thumbnail is an optional PNG thumbnail producer (used for non-GIF formats).
    public static func store(
        data: Data,
        in directory: URL,
        thumbnail: ((Data) -> Data?)? = nil
    ) throws -> StoredMedia {
        let format = MediaFormat.detect(data)
        let hash = DatabaseStore.sha256Hex(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = format == .unknown ? "png" : format.fileExtension
        let fileURL = directory.appendingPathComponent("\(hash).\(ext)")
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL, options: .atomic)
        }
        let thumbURL = directory.appendingPathComponent("\(hash)_thumb.png")
        if format != .gif, !FileManager.default.fileExists(atPath: thumbURL.path),
           let thumb = thumbnail?(data) {
            try? thumb.write(to: thumbURL, options: .atomic)
        }
        let thumbPath = FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL.path : fileURL.path
        return StoredMedia(
            imagePath: fileURL.path,
            thumbnailPath: thumbPath,
            format: format,
            contentHash: hash,
            byteSize: data.count
        )
    }
}

/// Pasteboard contents for dragging a clip out of the drawer (or copying it for paste).
/// Pure description so it can be unit-tested without AppKit.
public struct DragPayload: Equatable, Sendable {
    public struct Representation: Equatable, Sendable {
        public enum Value: Equatable, Sendable {
            case string(String)
            case data(Data)
        }
        public let type: String
        public let value: Value
        public init(type: String, value: Value) {
            self.type = type
            self.value = value
        }
    }

    /// One pasteboard item per entry. Multi-file clips produce one entry per file.
    public var items: [[Representation]]

    public init(items: [[Representation]]) {
        self.items = items
    }

    public var types: [String] {
        items.first?.map(\.type) ?? []
    }
}

public enum DragPayloadBuilder {
    public static let clipIDType = "io.clipdeck.clip-id"
    public static let fileURLType = "public.file-url"
    public static let urlType = "public.url"
    public static let stringType = "public.utf8-plain-text"
    public static let rtfType = "public.rtf"
    public static let htmlType = "public.html"

    /// Builds the pasteboard payload for item.
    /// Images and GIFs carry BOTH the durable file URL and the raw image bytes.
    /// Files carry real file URLs. Links carry a URL plus the plain string.
    /// Text, code and colors carry the plain string. With `includeRichText`, text, code and links
    /// also carry their stored RTF and HTML.
    public static func payload(
        for item: ClipItem,
        includeRichText: Bool = true,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        readFile: (String) -> Data? = { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
    ) -> DragPayload {
        let idRep = DragPayload.Representation(type: clipIDType, value: .string(item.id))

        switch item.kind {
        case .image:
            var reps: [DragPayload.Representation] = [idRep]
            if let path = item.imagePath, fileExists(path) {
                reps.append(.init(type: fileURLType, value: .string(URL(fileURLWithPath: path).absoluteString)))
                if let data = readFile(path) {
                    let format = MediaFormat.detect(data)
                    reps.append(.init(type: format.pasteboardType, value: .data(data)))
                }
            }
            return DragPayload(items: [reps])

        case .file:
            let existing = item.filePaths.filter(fileExists)
            let paths = existing.isEmpty ? item.filePaths : existing
            let items = paths.enumerated().map { idx, path -> [DragPayload.Representation] in
                var reps: [DragPayload.Representation] = []
                if idx == 0 { reps.append(idRep) }
                reps.append(.init(type: fileURLType, value: .string(URL(fileURLWithPath: path).absoluteString)))
                if paths.count == 1,
                   MediaLibrary.imageExtensions.contains((path as NSString).pathExtension.lowercased()),
                   fileExists(path),
                   let data = readFile(path) {
                    reps.append(.init(type: MediaFormat.detect(data).pasteboardType, value: .data(data)))
                }
                return reps
            }
            if existing.isEmpty {
                return DragPayload(items: [[idRep, .init(type: stringType, value: .string(item.textContent))]])
            }
            return DragPayload(items: items.isEmpty ? [[idRep]] : items)

        case .link:
            let trimmed = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            var reps: [DragPayload.Representation] = [idRep]
            if let url = URL(string: trimmed) {
                reps.append(.init(type: urlType, value: .string(url.absoluteString)))
            }
            reps.append(.init(type: stringType, value: .string(trimmed)))
            if includeRichText { reps += richTextRepresentations(for: item) }
            return DragPayload(items: [reps])

        case .text, .code:
            var reps: [DragPayload.Representation] = [idRep, .init(type: stringType, value: .string(item.textContent))]
            if includeRichText { reps += richTextRepresentations(for: item) }
            return DragPayload(items: [reps])

        case .color:
            return DragPayload(items: [[idRep, .init(type: stringType, value: .string(item.textContent))]])
        }
    }

    public static func richTextRepresentations(for item: ClipItem) -> [DragPayload.Representation] {
        var reps: [DragPayload.Representation] = []
        if let rtf = item.rtfData { reps.append(.init(type: rtfType, value: .data(rtf))) }
        if let html = item.htmlData { reps.append(.init(type: htmlType, value: .string(html))) }
        return reps
    }
}
