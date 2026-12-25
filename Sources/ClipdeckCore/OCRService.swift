import CoreGraphics
import Foundation
import ImageIO
import Vision

public final class OCRService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.clipdeck.ocr", qos: .utility)

    public init() {}

    public func recognizeText(at imageURL: URL, completion: @escaping @Sendable (String?) -> Void) {
        queue.async {
            let text = Self.recognizeSync(at: imageURL)
            completion(text)
        }
    }

    public static func recognizeSync(at imageURL: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        } catch {
            return nil
        }
    }
}
