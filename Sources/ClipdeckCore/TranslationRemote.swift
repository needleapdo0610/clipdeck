import Foundation

/// An AI provider over HTTPS with a strict timeout.
public struct RemoteTranslator: SegmentTranslator {
    public let engine: TranslationEngine
    public let baseURL: String
    public let model: String
    public let apiKey: String
    public var session: URLSession = .shared
    public init(engine: TranslationEngine, baseURL: String, model: String, apiKey: String, session: URLSession = .shared) { self.engine = engine; self.baseURL = baseURL; self.model = model; self.apiKey = apiKey; self.session = session }

    public func translate(_ segments: [String], from source: String, to target: String) async throws -> [String] {
        let request = try TranslationProviderAPI.request(engine: engine, baseURL: baseURL, model: model, apiKey: apiKey, segments: segments, source: source, target: target)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw TranslationProviderError.http(http.statusCode) }
        return try TranslationProviderAPI.parse(engine: engine, data: data, expectedCount: segments.count)
    }
}

