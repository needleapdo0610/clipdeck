import Foundation

public struct ReleaseMetadata: Codable, Equatable, Sendable {
    public let tagName: String
    public let htmlURL: String
    public let body: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
    }

    public init(tagName: String, htmlURL: String, body: String? = nil) {
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.body = body
    }
}

public enum UpdateCheckOutcome: Equatable, Sendable {
    case upToDate(current: String)
    case available(latest: String, releaseURL: String, notes: String?)
    case failed(message: String, silentInBackground: Bool)
}

public enum SemVer {
    public static func parse(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
            .split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return cleaned.split(separator: ".").compactMap { Int($0) }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = parse(candidate)
        let b = parse(current)
        let n = max(a.count, b.count)
        guard n > 0 else { return false }
        for i in 0..<n {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}

public final class UpdateChecker: @unchecked Sendable {
    public static let defaultFeedURL = URL(string: "https://api.github.com/repos/needleapdo0610/clipdeck/releases/latest")!
    public static let dailyInterval: TimeInterval = 24 * 60 * 60

    public typealias DataLoader = @Sendable (URL) async throws -> Data
    public typealias SignatureVerifier = @Sendable (URL) -> Bool

    private let feedURL: URL
    private let loader: DataLoader
    private let verifier: SignatureVerifier

    public init(
        feedURL: URL = UpdateChecker.defaultFeedURL,
        loader: @escaping DataLoader = { url in
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("Clipdeck-Updater", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(domain: "UpdateChecker", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub API returned HTTP \(http.statusCode)"])
            }
            return data
        },
        verifier: @escaping SignatureVerifier = { UpdateChecker.defaultCodesignVerifier(at: $0) }
    ) {
        self.feedURL = feedURL
        self.loader = loader
        self.verifier = verifier
    }

    public func shouldRunDailyCheck(enabled: Bool, lastCheckedAt: Date?, now: Date = Date()) -> Bool {
        guard enabled else { return false }
        guard let last = lastCheckedAt else { return true }
        return now.timeIntervalSince(last) >= Self.dailyInterval
    }

    public func check(currentVersion: String, manual: Bool) async -> UpdateCheckOutcome {
        do {
            let data = try await loader(feedURL)
            let meta = try JSONDecoder().decode(ReleaseMetadata.self, from: data)
            if SemVer.isNewer(meta.tagName, than: currentVersion) {
                return .available(latest: meta.tagName, releaseURL: meta.htmlURL, notes: meta.body)
            }
            return .upToDate(current: currentVersion)
        } catch {
            return .failed(message: "Could not check for updates: \(error.localizedDescription)", silentInBackground: !manual)
        }
    }

    public func verifyDownloadedUpdate(at url: URL) -> Bool {
        verifier(url)
    }

    public static func defaultCodesignVerifier(at url: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["--verify", "--deep", "--strict", url.path]
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
}
