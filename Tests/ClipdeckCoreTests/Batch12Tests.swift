import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Batch 12 — Automation, Diagnostics, and Update Checks")
struct Batch12Tests {
    private func makeTempDB() throws -> (DatabaseStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-b12-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try DatabaseStore(path: dir.appendingPathComponent("clips.sqlite").path)
        return (store, dir)
    }

    @Test("#49 Automation CLI gets recent non-sensitive clip, adds text/link, pins, and rejects locked targets")
    func automationCLI() throws {
        let (store, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let normal = try store.insertOrBump(ClipItem(kind: .text, contentHash: "h1", textContent: "hello automation", title: "hello automation"))
        _ = try store.insertOrBump(ClipItem(kind: .text, contentHash: "h2", textContent: "Bearer eyJhbGciOiJIUzI1NiJ9.secretpayload.sig123456", title: "token"))
        _ = try store.insertOrBump(ClipItem(kind: .text, contentHash: "h3", textContent: "from passwords", title: "pw", sourceBundleID: "com.apple.Passwords"))

        let unlocked = try store.createPinboard(name: "Reading", colorHex: "#0A84FF")
        let locked = try store.createPinboard(name: "Vault", colorHex: "#FF453A")
        try store.setPinboardLocked(id: locked.id, locked: true)

        let service = AutomationService(store: store, ignoredBundleIDs: ["com.apple.Passwords"])

        let recent = try service.getRecentClip()
        #expect(recent.id == normal.id)

        let addJSON = try AutomationService.runCLI(arguments: ["add", "https://example.com/docs", "--pinboard", "Reading"], service: service)
        #expect(addJSON.contains("https://example.com/docs"))
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: unlocked.id)).count == 1)

        let pinJSON = try AutomationService.runCLI(arguments: ["pin", normal.id, "Reading"], service: service)
        #expect(pinJSON.contains("ok"))

        #expect(throws: AutomationError.self) {
            _ = try service.addClip(text: "nope", pinboardName: "Vault")
        }
        #expect(throws: AutomationError.emptyInput) {
            _ = try service.addClip(text: "   ")
        }
    }

    @Test("#54 Diagnostics logger records only state/codes and excludes clipboard content")
    func diagnosticsRedaction() {
        let logger = DiagnosticsLogger()
        #expect(!logger.isRecording)
        logger.record(event: "ignored.when.stopped", code: "SKIP")

        logger.start()
        #expect(logger.isRecording)
        logger.record(
            event: "clipboard.captured",
            code: "OK",
            metadata: [
                "kind": "text",
                "clipboard_text": "SUPER_SECRET_CLIPBOARD_SAMPLE_12345",
                "content": "ANOTHER_SECRET_TEXT"
            ]
        )
        let report = logger.stopAndExport()
        #expect(!logger.isRecording)
        #expect(report.contains("clipboard.captured"))
        #expect(report.contains("kind=text"))
        #expect(!report.contains("SUPER_SECRET_CLIPBOARD_SAMPLE_12345"))
        #expect(!report.contains("ANOTHER_SECRET_TEXT"))
        #expect(!report.contains("ignored.when.stopped"))
    }

    @Test("#52 UpdateChecker handles up-to-date, available update, offline silent/manual errors, and signature verification")
    func updateChecker() async {
        let feedJSON = #"{"tag_name":"v1.4.0","html_url":"https://github.com/needleapdo0610/clipdeck/releases/tag/v1.4.0","body":"Bug fixes"}"#.data(using: .utf8)!

        let upToDateChecker = UpdateChecker(loader: { _ in feedJSON }, verifier: { _ in true })
        let resSame = await upToDateChecker.check(currentVersion: "1.4.0", manual: true)
        #expect(resSame == .upToDate(current: "1.4.0"))

        let resNew = await upToDateChecker.check(currentVersion: "1.3.2", manual: false)
        #expect(resNew == .available(latest: "v1.4.0", releaseURL: "https://github.com/needleapdo0610/clipdeck/releases/tag/v1.4.0", notes: "Bug fixes"))

        let offlineChecker = UpdateChecker(loader: { _ in throw URLError(.notConnectedToInternet) }, verifier: { _ in false })
        let bgErr = await offlineChecker.check(currentVersion: "1.3.2", manual: false)
        if case .failed(_, let silent) = bgErr { #expect(silent == true) } else { Issue.record("Expected silent bg error") }

        let manualErr = await offlineChecker.check(currentVersion: "1.3.2", manual: true)
        if case .failed(_, let silent) = manualErr { #expect(silent == false) } else { Issue.record("Expected visible manual error") }

        #expect(upToDateChecker.verifyDownloadedUpdate(at: URL(fileURLWithPath: "/tmp/good.app")) == true)
        #expect(offlineChecker.verifyDownloadedUpdate(at: URL(fileURLWithPath: "/tmp/bad.app")) == false)
    }
}
