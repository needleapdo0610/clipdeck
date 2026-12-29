import Foundation

// MARK: - #30 Quick Preview Routing

public enum PreviewRoute: Equatable, Sendable {
    case image(path: String)
    case pdf(url: URL)
    case audioVideo(url: URL)
    case quickLookFile(url: URL)
    case missingFile(path: String, fallbackText: String)
    case webLink(url: URL)
    case color(hex: String)
    case text(content: String)
}

public enum PreviewRouter {
    private static let audioVideoExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg",
        "mp4", "mov", "m4v", "avi", "mkv", "webm"
    ]

    public static func route(
        for item: ClipItem,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> PreviewRoute {
        switch item.kind {
        case .image:
            if let path = item.imagePath ?? item.thumbnailPath, fileExists(path) {
                return .image(path: path)
            }
            if let path = item.imagePath ?? item.thumbnailPath {
                return .missingFile(path: path, fallbackText: item.ocrText ?? item.textContent)
            }
            return .text(content: item.ocrText ?? item.textContent)

        case .file:
            if let first = item.filePaths.first {
                guard fileExists(first) else {
                    return .missingFile(path: first, fallbackText: item.filePaths.joined(separator: "\n"))
                }
                let url = URL(fileURLWithPath: first)
                let ext = url.pathExtension.lowercased()
                if ext == "pdf" {
                    return .pdf(url: url)
                }
                if audioVideoExtensions.contains(ext) {
                    return .audioVideo(url: url)
                }
                return .quickLookFile(url: url)
            }
            return .text(content: item.textContent)

        case .link:
            if let url = WebPreviewPolicy.allowedURL(from: item.textContent) {
                return .webLink(url: url)
            }
            return .text(content: item.textContent)

        case .color:
            return .color(hex: item.colorHex ?? item.textContent)

        case .text, .code:
            return .text(content: item.textContent)
        }
    }
}

// MARK: - #31 Link Metadata & Thumbnails

public struct LinkPreviewMetadata: Codable, Equatable, Sendable {
    public let url: String
    public let title: String?
    public let description: String?
    public let imageURL: String?
    public let fetchedAt: Date

    public init(url: String, title: String?, description: String?, imageURL: String?, fetchedAt: Date = Date()) {
        self.url = url
        self.title = title
        self.description = description
        self.imageURL = imageURL
        self.fetchedAt = fetchedAt
    }
}

public enum LinkMetadataPolicy {
    private static let sensitiveQueryKeys: Set<String> = [
        "token", "access_token", "id_token", "refresh_token", "auth", "apikey", "api_key",
        "key", "secret", "password", "passwd", "pwd", "sig", "signature", "session", "sessionid", "jwt", "bearer"
    ]

    public static func shouldFetch(
        url: URL,
        enabled: Bool,
        isIgnoredApp: Bool = false,
        isLocked: Bool = false
    ) -> Bool {
        guard enabled, !isIgnoredApp, !isLocked else { return false }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return false
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = components.queryItems {
            for item in items {
                let name = item.name.lowercased()
                if sensitiveQueryKeys.contains(name) { return false }
                if let val = item.value, val.count >= 24,
                   (val.hasPrefix("sk-") || val.hasPrefix("ghp_") || val.hasPrefix("eyJ")) {
                    return false
                }
            }
        }
        return true
    }
}

public enum LinkMetadataParser {
    public static func parse(html: String, baseURL: URL) -> LinkPreviewMetadata {
        let ogTitle = metaContent(in: html, property: "og:title")
        let titleTag = firstCapture(in: html, pattern: "<title[^>]*>([^<]+)</title>")
        let title = (ogTitle ?? titleTag)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let ogDesc = metaContent(in: html, property: "og:description")
        let metaDesc = metaContent(in: html, name: "description")
        let desc = (ogDesc ?? metaDesc)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let rawImg = metaContent(in: html, property: "og:image")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedImg: String?
        if let rawImg, !rawImg.isEmpty {
            resolvedImg = URL(string: rawImg, relativeTo: baseURL)?.absoluteURL.absoluteString
        } else {
            resolvedImg = nil
        }

        return LinkPreviewMetadata(
            url: baseURL.absoluteString,
            title: title?.isEmpty == false ? title : nil,
            description: desc?.isEmpty == false ? desc : nil,
            imageURL: resolvedImg
        )
    }

    private static func metaContent(in html: String, property: String) -> String? {
        let p1 = "<meta[^>]+property=[\"']" + NSRegularExpression.escapedPattern(for: property) + "[\"'][^>]+content=[\"']([^\"']+)[\"']"
        let p2 = "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']" + NSRegularExpression.escapedPattern(for: property) + "[\"']"
        return firstCapture(in: html, pattern: p1) ?? firstCapture(in: html, pattern: p2)
    }

    private static func metaContent(in html: String, name: String) -> String? {
        let p1 = "<meta[^>]+name=[\"']" + NSRegularExpression.escapedPattern(for: name) + "[\"'][^>]+content=[\"']([^\"']+)[\"']"
        let p2 = "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+name=[\"']" + NSRegularExpression.escapedPattern(for: name) + "[\"']"
        return firstCapture(in: html, pattern: p1) ?? firstCapture(in: html, pattern: p2)
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}

public final class LinkPreviewFetcher: @unchecked Sendable {
    public typealias Loader = @Sendable (URL) async throws -> Data
    private let cacheDirectory: URL
    private let loader: Loader

    public init(cacheDirectory: URL, loader: @escaping Loader = LinkPreviewFetcher.defaultLoader) {
        self.cacheDirectory = cacheDirectory
        self.loader = loader
    }

    public static let defaultLoader: Loader = { url in
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) Clipdeck/1.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        return data
    }

    public func cachedMetadata(for url: URL) -> LinkPreviewMetadata? {
        let file = cacheFileURL(for: url)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(LinkPreviewMetadata.self, from: data)
    }

    public func fetchIfAllowed(
        url: URL,
        enabled: Bool,
        isIgnoredApp: Bool = false,
        isLocked: Bool = false
    ) async -> LinkPreviewMetadata? {
        guard LinkMetadataPolicy.shouldFetch(url: url, enabled: enabled, isIgnoredApp: isIgnoredApp, isLocked: isLocked) else {
            return nil
        }
        if let cached = cachedMetadata(for: url) {
            return cached
        }
        do {
            let data = try await loader(url)
            guard let html = String(data: data.prefix(256 * 1024), encoding: .utf8)
                    ?? String(data: data.prefix(256 * 1024), encoding: .isoLatin1) else {
                return nil
            }
            let meta = LinkMetadataParser.parse(html: html, baseURL: url)
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            if let encoded = try? JSONEncoder().encode(meta) {
                try? encoded.write(to: cacheFileURL(for: url), options: .atomic)
            }
            return meta
        } catch {
            return nil
        }
    }

    private func cacheFileURL(for url: URL) -> URL {
        let key = ClipDraft.contentHash(forText: url.absoluteString)
        return cacheDirectory.appendingPathComponent("\(key).json")
    }
}

// MARK: - #32 In-App Web Preview Policy

public enum WebPreviewPolicy {
    public static func allowedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

// MARK: - #38 System Sharing Payloads

public enum SharePayload: Equatable, Sendable {
    case text(String)
    case url(URL)
    case imageFile(URL)
    case files([URL])
    case empty
}

public enum SharePayloadBuilder {
    public static func payload(
        for item: ClipItem,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> SharePayload {
        switch item.kind {
        case .link:
            if let url = WebPreviewPolicy.allowedURL(from: item.textContent) {
                return .url(url)
            }
            return item.textContent.isEmpty ? .empty : .text(item.textContent)
        case .image:
            if let path = item.imagePath ?? item.thumbnailPath, fileExists(path) {
                return .imageFile(URL(fileURLWithPath: path))
            }
            return .empty
        case .file:
            let existing = item.filePaths.filter(fileExists).map { URL(fileURLWithPath: $0) }
            return existing.isEmpty ? .empty : .files(existing)
        case .text, .code, .color:
            let t = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? .empty : .text(item.textContent)
        }
    }
}

// MARK: - #50 Continuity Camera Scan Importer

public enum ContinuityScanImporter {
    public static func importScannedImageData(
        _ data: Data,
        store: DatabaseStore,
        mediaDirectory: URL,
        thumbnail: @escaping (Data) -> Data? = { _ in nil }
    ) throws -> ClipItem {
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        let format = MediaFormat.detect(data)
        let tmp = mediaDirectory.appendingPathComponent("scan-\(UUID().uuidString).\(format.fileExtension)")
        try data.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let importer = ClipImporter(store: store, mediaDirectory: mediaDirectory, thumbnail: thumbnail)
        let saved = try importer.importFiles([tmp], pinboardID: nil, sourceName: "iPhone Scan", sourceBundleID: "com.apple.ContinuityCamera")
        guard let first = saved.first else {
            throw NSError(domain: "ContinuityScanImporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to import scanned image"])
        }
        return first
    }
}
