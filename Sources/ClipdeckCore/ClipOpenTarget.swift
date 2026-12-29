import Foundation

public enum ClipOpenResolution: Equatable, Sendable {
    case url(URL)
    case file(URL)
    case missingFile(String)
    case unsupported

    /// The URL to hand to NSWorkspace, present only when the item can be opened right now.
    public var openableURL: URL? {
        switch self {
        case .url(let url), .file(let url): return url
        case .missingFile, .unsupported: return nil
        }
    }
}

public enum ClipOpenTarget {
    /// Resolves what ⌘O opens for a clip. Links only open as http/https; files and images only when present on disk.
    public static func resolve(
        for item: ClipItem,
        mediaDirectory: URL = ClipdeckPaths.mediaDirectory,
        fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)
    ) -> ClipOpenResolution {
        switch item.kind {
        case .link:
            return LinkURL.validated(item.textContent).map(ClipOpenResolution.url) ?? .unsupported
        case .file:
            guard let path = item.filePaths.first else { return .unsupported }
            return fileExists(path) ? .file(URL(fileURLWithPath: path)) : .missingFile(path)
        case .image:
            guard let path = item.imagePath, !path.isEmpty else { return .unsupported }
            // Stored paths are absolute; resolving only the file name keeps ⌘O inside Clipdeck's media folder.
            let url = mediaDirectory.appendingPathComponent((path as NSString).lastPathComponent)
            return fileExists(url.path) ? .file(url) : .missingFile(url.path)
        case .text, .code, .color:
            return .unsupported
        }
    }
}
