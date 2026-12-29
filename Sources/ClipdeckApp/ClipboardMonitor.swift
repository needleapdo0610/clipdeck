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
    public var onClipCaptured: ((ClipItem) -> Void)?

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


    // Consume a known pasteboard change immediately, without leaving suppression pending.
    func discardCurrentChange() {
        guard NSPasteboard.general.changeCount != lastChangeCount else { return }
        suppressNextCapture()
        poll(allowPaused: true)
    }

    func captureTextViewCopy() { poll(allowClipdeck: true) }

    static func gifData(on pb: NSPasteboard) -> Data? {
        let preferred = [
            NSPasteboard.PasteboardType("com.compuserve.gif"),
            NSPasteboard.PasteboardType("public.gif"),
            NSPasteboard.PasteboardType("GIF")
        ]
        for type in preferred + (pb.types ?? []) {
            guard let data = pb.data(forType: type), MediaFormat.detect(data) == .gif else { continue }
            return data
        }
        return nil
    }

    static func gifURL(on pb: NSPasteboard) -> URL? {
        var candidates: [String] = []
        if let s = pb.string(forType: .URL) { candidates.append(s) }
        if let s = pb.string(forType: .string) { candidates.append(s) }
        if let html = pb.string(forType: .html) {
            let pattern = #"https?://[^"'\\s>]+\\.gif[^"'\\s>]*"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(html.startIndex..<html.endIndex, in: html)
                for match in regex.matches(in: html, range: range) {
                    if let r = Range(match.range, in: html) { candidates.append(String(html[r])) }
                }
            }
        }
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            if url.path.lowercased().hasSuffix(".gif") || trimmed.lowercased().contains(".gif") {
                return url
            }
        }
        return nil
    }

    static func downloadGIF(_ url: URL) -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("image/gif,image/*;q=0.8", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0)
        var result: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data, MediaFormat.detect(data) == .gif { result = data }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
        return result
    }

    private func poll(allowClipdeck: Bool = false, allowPaused: Bool = false) {
        guard !isPaused || allowPaused else { return }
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

        if !allowClipdeck && sourceBundle == Bundle.main.bundleIdentifier {
            return
        }

        if PrivacyFilter.shouldIgnore(
            pasteboardTypes: types,
            sourceBundleID: sourceBundle,
            ignoredBundleIDs: settings.ignoredBundleIDs,
            ignoreConfidential: settings.ignoreConfidentialContent,
            ignoreTransient: settings.ignoreTransientContent
        ) {
            return
        }

        // 1. File URLs (image/GIF files are copied into durable media storage)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            if urls.contains(where: { MediaLibrary.isImageFile($0) }) {
                captureImageFiles(urls, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
            } else {
                captureFiles(urls, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
            }
            return
        }

        // 2. GIF data first: GIF copies often also carry a flattened TIFF/PNG preview.
        // Scan every pasteboard type, not only com.compuserve.gif, and keep bytes that start with GIF8.
        if let gifData = Self.gifData(on: pb) {
            captureImage(gifData, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
            return
        }
        // Browser copies of a GIF are often flattened to PNG, but still carry the .gif URL.
        if let gifURL = Self.gifURL(on: pb) {
            let fallback = pb.data(forType: .png) ?? pb.data(forType: .tiff)
            mediaQueue.async { [weak self] in
                guard let self else { return }
                if let gifData = Self.downloadGIF(gifURL) {
                    self.captureImage(gifData, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
                } else if let fallback, !fallback.isEmpty {
                    self.captureImage(fallback, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
                }
            }
            return
        }

        // 3. Image data (PNG, TIFF, or file promises resolved to image bytes)
        if let imgData = pb.data(forType: .png) ?? pb.data(forType: .tiff), !imgData.isEmpty {
            captureImage(imgData, sourceName: sourceName, sourceBundle: sourceBundle, settings: settings)
            return
        }

        // 3. Text / Code / Link / Color
        if let text = pb.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            captureText(
                text,
                rtf: RichTextSupport.boundedRTF(pb.data(forType: .rtf)),
                html: RichTextSupport.sanitizeHTML(pb.string(forType: .html)),
                sourceName: sourceName,
                sourceBundle: sourceBundle,
                settings: settings
            )
        }
    }

    private func captureText(_ text: String, rtf: Data?, html: String?, sourceName: String?, sourceBundle: String?, settings: ClipdeckSettings) {
        let classified = ContentClassifier.classify(text: text)
        let keepsFormatting = [ClipKind.text, .link, .code].contains(classified.kind)
        let hash = ClipDraft.contentHash(forText: text)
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
            byteSize: text.utf8.count,
            rtfData: keepsFormatting ? rtf : nil,
            htmlData: keepsFormatting ? html : nil
        )
        do {
            let saved = try store.insertOrBump(item)
            try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
            DispatchQueue.main.async { [weak self] in
                self?.onClipsChanged?()
                self?.onClipCaptured?(saved)
            }
        } catch {
            NSLog("Clipdeck captureText error: %@", error.localizedDescription)
        }
    }

    private func captureFiles(_ urls: [URL], sourceName: String?, sourceBundle: String?, settings: ClipdeckSettings) {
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
            let saved = try store.insertOrBump(item)
            try store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
            DispatchQueue.main.async { [weak self] in
                self?.onClipsChanged?()
                self?.onClipCaptured?(saved)
            }
        } catch {
            NSLog("Clipdeck captureFiles error: %@", error.localizedDescription)
        }
    }

    private func captureImageFiles(_ urls: [URL], sourceName: String?, sourceBundle: String?, settings: ClipdeckSettings) {
        mediaQueue.async { [weak self] in
            guard let self else { return }
            let importer = ClipImporter(store: self.store, mediaDirectory: ClipdeckPaths.mediaDirectory, thumbnail: { data in
                Self.makeThumbnailPNG(fromData: data, maxDimension: 480)
            })
            do {
                let saved = try importer.importFiles(urls, pinboardID: nil, sourceName: sourceName, sourceBundleID: sourceBundle)
                try self.store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
                DispatchQueue.main.async { self.onClipsChanged?() }
                for clip in saved where clip.kind == .image {
                    self.runOCR(for: clip)
                }
            } catch {
                NSLog("Clipdeck captureImageFiles error: %@", error.localizedDescription)
            }
        }
    }

    private func runOCR(for clip: ClipItem) {
        guard let path = clip.imagePath else { return }
        ocrService.recognizeText(at: URL(fileURLWithPath: path)) { [weak self] recognized in
            guard let self, let recognized, !recognized.isEmpty else { return }
            try? self.store.updateOCRText(clipID: clip.id, text: recognized)
            DispatchQueue.main.async {
                self.onClipsChanged?()
            }
        }
    }

    private func captureImage(_ rawData: Data, sourceName: String?, sourceBundle: String?, settings: ClipdeckSettings) {
        mediaQueue.async { [weak self] in
            guard let self else { return }
            let format = MediaFormat.detect(rawData)
            // Keep GIF/JPEG/WebP bytes verbatim; normalize other bitmap data (e.g. TIFF) to PNG.
            let storedData: Data
            if format == .gif || format == .png || format == .jpeg || format == .webp {
                storedData = rawData
            } else if let rep = NSBitmapImageRep(data: rawData),
                      let pngData = rep.representation(using: .png, properties: [:]) {
                storedData = pngData
            } else {
                return
            }

            do {
                let stored = try MediaLibrary.store(data: storedData, in: ClipdeckPaths.mediaDirectory) { data in
                    Self.makeThumbnailPNG(fromData: data, maxDimension: 480)
                }
                if let thumbImg = NSImage(contentsOfFile: stored.thumbnailPath) {
                    MediaCache.shared.storeThumbnail(thumbImg, forPath: stored.thumbnailPath)
                }

                let rep = NSBitmapImageRep(data: storedData)
                let dims = rep.map { "\($0.pixelsWide)×\($0.pixelsHigh)" } ?? ""
                let label = stored.format == .gif ? "GIF" : "Image"
                let frames = stored.format == .gif ? MediaFormat.gifFrameCount(storedData) : 1
                let title = dims.isEmpty ? label : "\(label) \(dims)"
                var subtitle = dims
                if stored.format == .gif && frames > 1 { subtitle += " · \(frames) frames" }
                subtitle += (subtitle.isEmpty ? "" : " · ") + ClipItem.formatBytes(storedData.count)
                let item = ClipItem(
                    kind: .image,
                    contentHash: stored.contentHash,
                    textContent: title,
                    title: title,
                    subtitle: subtitle,
                    imagePath: stored.imagePath,
                    thumbnailPath: stored.thumbnailPath,
                    sourceAppName: sourceName,
                    sourceBundleID: sourceBundle,
                    byteSize: storedData.count
                )
                let saved = try self.store.insertOrBump(item)
                try self.store.prune(policy: settings.retentionPolicy, countLimit: settings.historyLimit)
                DispatchQueue.main.async {
                    self.onClipsChanged?()
                }

                // Run Vision OCR off main thread and index into FTS5
                self.ocrService.recognizeText(at: URL(fileURLWithPath: stored.imagePath)) { [weak self] recognized in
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

    static func makeThumbnailPNG(fromData data: Data, maxDimension: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return makeThumbnailPNG(source: source, maxDimension: maxDimension)
    }

    private static func makeThumbnailPNG(from url: URL, maxDimension: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return makeThumbnailPNG(source: source, maxDimension: maxDimension)
    }

    private static func makeThumbnailPNG(source: CGImageSource, maxDimension: Int) -> Data? {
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
