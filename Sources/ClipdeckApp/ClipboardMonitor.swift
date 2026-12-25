import AppKit
import ClipdeckCore
import Foundation
import ImageIO

public final class ClipboardMonitor: @unchecked Sendable {
    private let store: DatabaseStore
    private let ocrService: OCRService
    private let mediaQueue = DispatchQueue(label: "io.clipdeck.media.save", qos: .utility)

    private var timer: Timer?
    private var lastChangeCount: Int
    private var suppressCount: Int = 0

    public var isPaused: Bool = false
    public var settingsProvider: () -> ClipdeckSettings
    public var onClipsChanged: (() -> Void)?

    public init(
        store: DatabaseStore,
        ocrService: OCRService = OCRService(),
        settingsProvider: @escaping () -> ClipdeckSettings
    ) {
        self.store = store
        self.ocrService = ocrService
        self.settingsProvider = settingsProvider
        self.lastChangeCount = NSPasteboard.general.changeCount
    }

    public func start() {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func suppressNextCapture() {
        suppressCount += 1
    }

    private func poll() {
        guard !isPaused else { return }
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if suppressCount > 0 {
            suppressCount -= 1
            return
        }

        let types = pb.types?.map(\.rawValue) ?? []
        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceBundle = frontApp?.bundleIdentifier
        let sourceName = frontApp?.localizedName
        let settings = settingsProvider()

        if sourceBundle == Bundle.main.bundleIdentifier {
            return
        }

        if PrivacyFilter.shouldIgnore(
            pasteboardTypes: types,
            sourceBundleID: sourceBundle,
            ignoredBundleIDs: settings.ignoredBundleIDs
        ) {
            return
        }

        // 1. File URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            captureFiles(urls, sourceName: sourceName, sourceBundle: sourceBundle, limit: settings.historyLimit)
            return
        }

        // 2. Image data (PNG or TIFF)
        if let imgData = pb.data(forType: .png) ?? pb.data(forType: .tiff), !imgData.isEmpty {
            captureImage(imgData, sourceName: sourceName, sourceBundle: sourceBundle, limit: settings.historyLimit)
            return
        }

        // 3. Text / Code / Link / Color
        if let text = pb.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            captureText(text, sourceName: sourceName, sourceBundle: sourceBundle, limit: settings.historyLimit)
        }
    }

    private func captureText(_ text: String, sourceName: String?, sourceBundle: String?, limit: Int) {
        let classified = ContentClassifier.classify(text: text)
        let hash = DatabaseStore.sha256Hex("text:\(text)")
        let item = ClipItem(
            kind: classified.kind,
            contentHash: hash,
            textContent: text,
            title: classified.title,
            subtitle: classified.subtitle,
            urlHost: classified.urlHost,
            codeLanguage: classified.codeLanguage,
            colorHex: classified.colorHex,
            sourceAppName: sourceName,
            sourceBundleID: sourceBundle,
            byteSize: text.utf8.count
        )
        do {
            try store.insertOrBump(item)
            try store.pruneToLimit(limit)
            DispatchQueue.main.async { [weak self] in
                self?.onClipsChanged?()
            }
        } catch {
            NSLog("Clipdeck captureText error: %@", error.localizedDescription)
        }
    }

    private func captureFiles(_ urls: [URL], sourceName: String?, sourceBundle: String?, limit: Int) {
        let paths = urls.map(\.path)
        let hash = DatabaseStore.sha256Hex("files:\(paths.joined(separator: "|"))")
        let first = urls[0]
        let totalBytes = urls.reduce(0) { acc, url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            return acc + size
        }
        let title = urls.count == 1 ? first.lastPathComponent : "\(first.lastPathComponent) +\(urls.count - 1)"
        let subtitle = first.deletingLastPathComponent().path
        let item = ClipItem(
            kind: .file,
            contentHash: hash,
            textContent: paths.joined(separator: "\n"),
            title: title,
            subtitle: subtitle,
            filePaths: paths,
            sourceAppName: sourceName,
            sourceBundleID: sourceBundle,
            byteSize: totalBytes
        )
        do {
            try store.insertOrBump(item)
            try store.pruneToLimit(limit)
            DispatchQueue.main.async { [weak self] in
                self?.onClipsChanged?()
            }
        } catch {
            NSLog("Clipdeck captureFiles error: %@", error.localizedDescription)
        }
    }

    private func captureImage(_ rawData: Data, sourceName: String?, sourceBundle: String?, limit: Int) {
        mediaQueue.async { [weak self] in
            guard let self else { return }
            guard let rep = NSBitmapImageRep(data: rawData),
                  let pngData = rep.representation(using: .png, properties: [:]) else {
                return
            }

            let hash = DatabaseStore.sha256Hex(pngData)
            let mediaDir = ClipdeckPaths.mediaDirectory
            let fullURL = mediaDir.appendingPathComponent("\(hash).png")
            let thumbURL = mediaDir.appendingPathComponent("\(hash)_thumb.png")

            do {
                if !FileManager.default.fileExists(atPath: fullURL.path) {
                    try pngData.write(to: fullURL, options: .atomic)
                }
                if !FileManager.default.fileExists(atPath: thumbURL.path),
                   let thumbData = Self.makeThumbnailPNG(from: fullURL, maxDimension: 480) {
                    try thumbData.write(to: thumbURL, options: .atomic)
                }
                if let thumbImg = NSImage(contentsOf: thumbURL) {
                    MediaCache.shared.storeThumbnail(thumbImg, forPath: thumbURL.path)
                }

                let dims = "\(rep.pixelsWide)×\(rep.pixelsHigh)"
                let item = ClipItem(
                    kind: .image,
                    contentHash: hash,
                    textContent: "Image \(dims)",
                    title: "Image \(dims)",
                    subtitle: "\(dims) · \(ClipItem.formatBytes(pngData.count))",
                    imagePath: fullURL.path,
                    thumbnailPath: thumbURL.path,
                    sourceAppName: sourceName,
                    sourceBundleID: sourceBundle,
                    byteSize: pngData.count
                )
                let saved = try self.store.insertOrBump(item)
                try self.store.pruneToLimit(limit)
                DispatchQueue.main.async {
                    self.onClipsChanged?()
                }

                // Run Vision OCR off main thread and index into FTS5
                self.ocrService.recognizeText(at: fullURL) { [weak self] recognized in
                    guard let self, let recognized, !recognized.isEmpty else { return }
                    try? self.store.updateOCRText(clipID: saved.id, text: recognized)
                    DispatchQueue.main.async {
                        self.onClipsChanged?()
                    }
                }
            } catch {
                NSLog("Clipdeck captureImage error: %@", error.localizedDescription)
            }
        }
    }

    private static func makeThumbnailPNG(from url: URL, maxDimension: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgThumb)
        return rep.representation(using: .png, properties: [:])
    }
}
