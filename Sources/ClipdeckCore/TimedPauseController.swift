import Foundation

/// Preset durations for timed clipboard capture pause (#41).
public enum PauseDuration: Equatable, Sendable {
    case minutes5
    case minutes15
    case hour1
    case indefinite

    public var title: String {
        switch self {
        case .minutes5: return "5 Minutes"
        case .minutes15: return "15 Minutes"
        case .hour1: return "1 Hour"
        case .indefinite: return "Until Resumed"
        }
    }

    public var interval: TimeInterval? {
        switch self {
        case .minutes5: return 5 * 60
        case .minutes15: return 15 * 60
        case .hour1: return 60 * 60
        case .indefinite: return nil
        }
    }
}

/// Manages timed and indefinite clipboard pause using wall-clock deadlines so wake-from-sleep auto-resumes accurately (#41).
public final class TimedPauseController {
    public private(set) var isPausedState: Bool = false
    public private(set) var resumeAt: Date?
    public var onStateChanged: ((Bool) -> Void)?

    public init() {}

    public func pause(for duration: PauseDuration, now: Date = Date()) {
        isPausedState = true
        resumeAt = duration.interval.map { now.addingTimeInterval($0) }
        onStateChanged?(true)
    }

    public func resume() {
        guard isPausedState else { return }
        isPausedState = false
        resumeAt = nil
        onStateChanged?(false)
    }

    /// Evaluates whether pause is still active at `now`; automatically resumes if the deadline has passed (including after sleep/wake).
    @discardableResult
    public func checkExpiration(now: Date = Date()) -> Bool {
        guard isPausedState else { return false }
        if let deadline = resumeAt, now >= deadline {
            resume()
            return false
        }
        return true
    }

    public func remainingTime(at now: Date = Date()) -> TimeInterval? {
        guard isPausedState, let deadline = resumeAt else { return nil }
        return max(0, deadline.timeIntervalSince(now))
    }
}

/// Parses and validates bundle ID entries without discarding valid ones (#43).
public enum BundleIDValidator {
    public struct Result: Equatable, Sendable {
        public let valid: [String]
        public let invalid: [String]
    }

    public static func parse(_ raw: String) -> Result {
        var valid: [String] = []
        var invalid: [String] = []
        var seen: Set<String> = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if isValidBundleID(trimmed) {
                let key = trimmed.lowercased()
                if seen.insert(key).inserted {
                    valid.append(trimmed)
                }
            } else {
                invalid.append(trimmed)
            }
        }
        return Result(valid: valid, invalid: invalid)
    }

    public static func isValidBundleID(_ value: String) -> Bool {
        guard value.contains("."), !value.hasPrefix("."), !value.hasSuffix("."), !value.contains("..") else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
