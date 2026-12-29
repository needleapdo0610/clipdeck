import Foundation

public struct DiagnosticEvent: Equatable, Sendable {
    public let timestamp: Date
    public let event: String
    public let code: String
    public let metadata: [String: String]

    public init(timestamp: Date = Date(), event: String, code: String = "OK", metadata: [String: String] = [:]) {
        self.timestamp = timestamp
        self.event = event
        self.code = code
        self.metadata = metadata
    }
}

public final class DiagnosticsLogger: @unchecked Sendable {
    public static let shared = DiagnosticsLogger()

    private static let allowedMetadataKeys: Set<String> = [
        "kind", "count", "state", "os", "version", "window", "enabled", "duration_s", "error_domain", "error_code"
    ]

    private let lock = NSLock()
    private var active = false
    private var startedAt: Date?
    private var events: [DiagnosticEvent] = []
    private let maxEvents: Int

    public init(maxEvents: Int = 500) {
        self.maxEvents = maxEvents
    }

    public var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    public func start(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        active = true
        startedAt = now
        events = [DiagnosticEvent(timestamp: now, event: "diagnostics.started", code: "OK", metadata: [
            "os": ProcessInfo.processInfo.operatingSystemVersionString
        ])]
    }

    public func record(event: String, code: String = "OK", metadata: [String: String] = [:], now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        var safeMeta: [String: String] = [:]
        for (k, v) in metadata where Self.allowedMetadataKeys.contains(k) {
            safeMeta[k] = String(v.prefix(64)).replacingOccurrences(of: "\n", with: " ")
        }
        events.append(DiagnosticEvent(timestamp: now, event: event, code: code, metadata: safeMeta))
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
    }

    public func stopAndExport(now: Date = Date()) -> String {
        lock.lock()
        let wasActive = active
        if wasActive {
            events.append(DiagnosticEvent(timestamp: now, event: "diagnostics.stopped", code: "OK"))
        }
        active = false
        let snapshot = events
        let start = startedAt
        events = []
        startedAt = nil
        lock.unlock()

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        var lines: [String] = [
            "Clipdeck Diagnostics Report (clipboard content excluded)",
            "Started: \(start.map { iso.string(from: $0) } ?? "n/a")",
            "Exported: \(iso.string(from: now))",
            "Events: \(snapshot.count)",
            "---"
        ]
        for ev in snapshot {
            let meta = ev.metadata.keys.sorted().map { "\($0)=\(ev.metadata[$0] ?? "")" }.joined(separator: " ")
            let suffix = meta.isEmpty ? "" : " [\(meta)]"
            lines.append("\(iso.string(from: ev.timestamp)) | \(ev.event) | \(ev.code)\(suffix)")
        }
        return lines.joined(separator: "\n")
    }
}
