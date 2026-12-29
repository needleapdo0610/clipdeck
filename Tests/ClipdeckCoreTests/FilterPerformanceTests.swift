import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Filter switch performance (1200 items)")
struct FilterPerformanceTests {
    @Test func filterQueriesOver1200ItemsStayFast() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try DatabaseStore(path: dir.appendingPathComponent("perf.sqlite").path)
        let now = Date()
        for i in 0..<1200 {
            let mod = i % 7
            let kind: ClipKind
            let text: String
            var imagePath: String? = nil
            var urlHost: String? = nil
            var colorHex: String? = nil
            var filePaths: [String] = []
            switch mod {
            case 0:
                kind = .text
                text = "Sample note item #\(i) with multiple words for realistic preview rendering."
            case 1:
                kind = .link
                text = "https://example.org/docs/guide/section-\(i)?tab=overview"
                urlHost = "example.org"
            case 2:
                kind = .code
                text = "func compute_\(i)(_ x: Int) -> Int { return x * 2 + \(i) }"
            case 3:
                kind = .image
                text = "Image \(i)"
                imagePath = "/tmp/sample-\(i).png"
            case 4:
                kind = .image
                text = "Animated GIF \(i)"
                imagePath = "/tmp/sample-\(i).gif"
            case 5:
                kind = .color
                text = "#88C0D0"
                colorHex = "#88C0D0"
            default:
                kind = .file
                text = "/tmp/report-\(i).pdf"
                filePaths = ["/tmp/report-\(i).pdf"]
            }
            let item = ClipItem(
                id: "perf-\(i)",
                kind: kind,
                contentHash: DatabaseStore.sha256Hex("\(kind.rawValue)-\(i)-\(text)"),
                textContent: text,
                title: "Item \(i)",
                urlHost: urlHost,
                colorHex: colorHex,
                imagePath: imagePath,
                thumbnailPath: imagePath,
                filePaths: filePaths,
                sourceAppName: "Notes",
                sourceBundleID: "com.apple.Notes",
                createdAt: now.addingTimeInterval(Double(-i)),
                updatedAt: now.addingTimeInterval(Double(-i))
            )
            _ = try store.insertOrBump(item)
        }

        let queries: [(String, ClipQuery)] = [
            ("All", ClipQuery(limit: 80)),
            ("Code", ClipQuery(kind: .code, limit: 80)),
            ("Link", ClipQuery(kind: .link, limit: 80)),
            ("Image", ClipQuery(kind: .image, limit: 80)),
            ("GIF", ClipQuery(gifOnly: true, limit: 80)),
            ("Color", ClipQuery(kind: .color, limit: 80)),
            ("File", ClipQuery(kind: .file, limit: 80)),
        ]

        for (name, query) in queries {
            let t0 = CFAbsoluteTimeGetCurrent()
            let rows = try store.fetchClips(query: query)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            #expect(!rows.isEmpty, "Expected rows for \(name)")
            #expect(ms < 50.0, "Filter \(name) took \(ms)ms (>50ms budget)")
        }
    }
}
