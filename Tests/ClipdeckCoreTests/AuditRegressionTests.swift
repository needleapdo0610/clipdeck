import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Audit Regression — Image Dedup")
struct AuditRegressionTests {
    @Test("Importing identical screenshot PNG with forceNew=false deduplicates instead of creating duplicate cards")
    func screenshotDedup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-dedup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try DatabaseStore(path: dir.appendingPathComponent("clips.sqlite").path)
        let media = dir.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x10, 0x20, 0x30, 0x40])
        let importer = ClipImporter(store: store, mediaDirectory: media, thumbnail: { $0 })

        let first = try importer.importImageData(png, title: "Screenshot", pinboardID: nil, sourceName: "Clipdeck", forceNew: false)
        let second = try importer.importImageData(png, title: "Screenshot", pinboardID: nil, sourceName: "Clipdeck", forceNew: false)
        #expect(first != nil && first?.id == second?.id)
        let all = try store.fetchClips(query: ClipQuery(limit: 20))
        #expect(all.count == 1)
    }
}
