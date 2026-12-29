import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Batch 7: Quick preview routing (#30)")
struct PreviewRoutingTests {
    @Test func routesEveryContentTypeAndMissingFileFallback() {
        let pdf = ClipItem(kind: .file, contentHash: "h1", textContent: "/tmp/doc.pdf", title: "doc.pdf", filePaths: ["/tmp/doc.pdf"])
        #expect(PreviewRouter.route(for: pdf, fileExists: { _ in true }) == .pdf(url: URL(fileURLWithPath: "/tmp/doc.pdf")))
        if case .missingFile(let path, _) = PreviewRouter.route(for: pdf, fileExists: { _ in false }) {
            #expect(path == "/tmp/doc.pdf")
        } else {
            Issue.record("Expected missingFile route")
        }

        let video = ClipItem(kind: .file, contentHash: "h2", textContent: "/tmp/demo.mp4", title: "demo.mp4", filePaths: ["/tmp/demo.mp4"])
        #expect(PreviewRouter.route(for: video, fileExists: { _ in true }) == .audioVideo(url: URL(fileURLWithPath: "/tmp/demo.mp4")))

        let audio = ClipItem(kind: .file, contentHash: "h3", textContent: "/tmp/note.m4a", title: "note.m4a", filePaths: ["/tmp/note.m4a"])
        #expect(PreviewRouter.route(for: audio, fileExists: { _ in true }) == .audioVideo(url: URL(fileURLWithPath: "/tmp/note.m4a")))

        let zip = ClipItem(kind: .file, contentHash: "h4", textContent: "/tmp/archive.zip", title: "archive.zip", filePaths: ["/tmp/archive.zip"])
        #expect(PreviewRouter.route(for: zip, fileExists: { _ in true }) == .quickLookFile(url: URL(fileURLWithPath: "/tmp/archive.zip")))

        let link = ClipItem(kind: .link, contentHash: "h5", textContent: "https://example.com/page", title: "example.com")
        #expect(PreviewRouter.route(for: link) == .webLink(url: URL(string: "https://example.com/page")!))

        let color = ClipItem(kind: .color, contentHash: "h6", textContent: "#FF6600", title: "#FF6600", colorHex: "#FF6600")
        #expect(PreviewRouter.route(for: color) == .color(hex: "#FF6600"))
    }
}

@Suite("Batch 7: Link metadata and thumbnails (#31)")
struct LinkMetadataTests {
    @Test func skipsDisabledIgnoredLockedAndSensitiveURLs() {
        let safe = URL(string: "https://example.com/article")!
        #expect(LinkMetadataPolicy.shouldFetch(url: safe, enabled: true))
        #expect(!LinkMetadataPolicy.shouldFetch(url: safe, enabled: false))
        #expect(!LinkMetadataPolicy.shouldFetch(url: safe, enabled: true, isIgnoredApp: true))
        #expect(!LinkMetadataPolicy.shouldFetch(url: safe, enabled: true, isLocked: true))

        let creds = URL(string: "https://user:pass@example.com/private")!
        #expect(!LinkMetadataPolicy.shouldFetch(url: creds, enabled: true))

        let token = URL(string: "https://example.com/cb?access_token=abc123456")!
        #expect(!LinkMetadataPolicy.shouldFetch(url: token, enabled: true))

        let local = URL(string: "http://localhost:3000/dashboard")!
        #expect(!LinkMetadataPolicy.shouldFetch(url: local, enabled: true))
    }

    @Test func fetchesParsesCachesAndHandlesTimeoutGracefully() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-b7-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let html = "<html><head><title>Fallback</title><meta property=\"og:title\" content=\"Swift Docs\"><meta property=\"og:description\" content=\"Language guide\"><meta property=\"og:image\" content=\"/og.png\"></head></html>"
        let fetcher = LinkPreviewFetcher(cacheDirectory: dir) { _ in Data(html.utf8) }
        let url = URL(string: "https://swift.org/docs")!

        let meta = await fetcher.fetchIfAllowed(url: url, enabled: true)
        #expect(meta?.title == "Swift Docs")
        #expect(meta?.description == "Language guide")
        #expect(meta?.imageURL == "https://swift.org/og.png")
        #expect(fetcher.cachedMetadata(for: url)?.title == "Swift Docs")

        let failing = LinkPreviewFetcher(cacheDirectory: dir.appendingPathComponent("fail")) { _ in
            throw URLError(.timedOut)
        }
        #expect(await failing.fetchIfAllowed(url: url, enabled: true) == nil)
    }
}

@Suite("Batch 7: Web preview, sharing, and Continuity scan (#32, #38, #50)")
struct WebShareScanTests {
    @Test func webPreviewAllowsOnlyHTTPAndHTTPS() {
        #expect(WebPreviewPolicy.allowedURL(from: "https://example.com") != nil)
        #expect(WebPreviewPolicy.allowedURL(from: "http://example.com/path") != nil)
        #expect(WebPreviewPolicy.allowedURL(from: "file:///etc/passwd") == nil)
        #expect(WebPreviewPolicy.allowedURL(from: "javascript:alert(1)") == nil)
        #expect(WebPreviewPolicy.allowedURL(from: "data:text/html,hi") == nil)
    }

    @Test func sharePayloadsCoverAllTypes() {
        let text = ClipItem(kind: .text, contentHash: "s1", textContent: "hello", title: "hello")
        #expect(SharePayloadBuilder.payload(for: text) == .text("hello"))

        let link = ClipItem(kind: .link, contentHash: "s2", textContent: "https://example.com", title: "example.com")
        #expect(SharePayloadBuilder.payload(for: link) == .url(URL(string: "https://example.com")!))

        let img = ClipItem(kind: .image, contentHash: "s3", textContent: "", title: "img", imagePath: "/tmp/a.png")
        #expect(SharePayloadBuilder.payload(for: img, fileExists: { _ in true }) == .imageFile(URL(fileURLWithPath: "/tmp/a.png")))
        #expect(SharePayloadBuilder.payload(for: img, fileExists: { _ in false }) == .empty)

        let files = ClipItem(kind: .file, contentHash: "s4", textContent: "/tmp/a.txt", title: "a.txt", filePaths: ["/tmp/a.txt", "/tmp/missing.txt"])
        #expect(SharePayloadBuilder.payload(for: files, fileExists: { $0 == "/tmp/a.txt" }) == .files([URL(fileURLWithPath: "/tmp/a.txt")]))
    }

    @Test func continuityScanImporterSavesSamplePNG() throws {
        let store = try DatabaseStore(path: ":memory:")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        // Minimal valid 1x1 PNG header + bytes
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let imported = try ContinuityScanImporter.importScannedImageData(png, store: store, mediaDirectory: dir)
        #expect(imported.kind == .image)
        #expect(imported.sourceAppName == "iPhone Scan")
        #expect(imported.imagePath != nil)
    }
}
