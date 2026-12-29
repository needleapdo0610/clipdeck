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


@Suite("Audit Regression — Hook Isolation")
struct AuditHookIsolationTests {
    @Test("All io.clipdeck.audit.* hooks are strictly compiled out of release builds (#if DEBUG)")
    func allAuditHooksAreExcludedFromReleaseBuilds() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")
        let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var hookCount = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let content = try String(contentsOf: file, encoding: .utf8)
            var debugStack: [Bool] = []
            for raw in content.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#if ") {
                    debugStack.append(line == "#if DEBUG")
                } else if line.hasPrefix("#else") || line.hasPrefix("#elseif") {
                    if !debugStack.isEmpty { debugStack[debugStack.count - 1] = false }
                } else if line == "#endif" {
                    _ = debugStack.popLast()
                } else if line.contains("io.clipdeck.audit.") {
                    hookCount += 1
                    #expect(debugStack.contains(true), "Audit hook must be guarded by #if DEBUG in \(file.lastPathComponent)")
                }
            }
        }
        #expect(hookCount == 12)
    }

    @Test("Drawer height clamping does not mutate persisted ClipdeckSettings")
    func drawerHeightAuditDoesNotPersistSettings() throws {
        let suite = "io.clipdeck.tests.audit-height." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(ClipdeckSettings().save(to: defaults))
        let before = try #require(defaults.data(forKey: ClipdeckSettings.defaultsKey))
        #expect(ClipdeckSettings.load(from: defaults).drawerHeight == nil)

        // Simulating audit height preview (clamped in memory without invoking settings.save)
        for previewHeight in [220.0, 460.0, 306.0] {
            let clamped = DrawerLayoutMetrics.clampedHeight(previewHeight, visibleDisplayHeight: 900)
            #expect(clamped >= DrawerLayoutMetrics.minHeight)
        }

        #expect(defaults.data(forKey: ClipdeckSettings.defaultsKey) == before)
        #expect(ClipdeckSettings.load(from: defaults).drawerHeight == nil)
    }
}
