import CoreGraphics
import Foundation
import ImageIO
import Vision

public enum OCRTextFormatter {
    public static func normalize(_ lines: [String]) -> String? {
        let parts = lines.flatMap { $0.components(separatedBy: .newlines) }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var result: [String] = []
        for part in parts {
            if part.isEmpty && (result.isEmpty || result.last == "") { continue }
            result.append(part)
        }
        if result.last == "" { result.removeLast() }
        return result.isEmpty ? nil : result.joined(separator: "\n")
    }
}

public final class OCRService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.clipdeck.ocr", qos: .utility)
    public init() {}
    public func recognizeText(at imageURL: URL, completion: @escaping @Sendable (String?) -> Void) {
        queue.async { completion(Self.recognizeSync(at: imageURL)) }
    }
    public static func recognizeSync(at imageURL: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return OCRService().recognizeText(in: image)
    }
    // Region uses Vision's normalized, lower-left coordinate system.
    public func recognizeText(in image: CGImage, region: CGRect? = nil) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        if let region { request.regionOfInterest = region }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return OCRTextFormatter.normalize((request.results ?? []).compactMap { $0.topCandidates(1).first?.string })
        } catch { return nil }
    }
    public func recognizeTextOrQR(in image: CGImage, region: CGRect? = nil) -> String? {
        let text = recognizeText(in: image, region: region)
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        if let region { request.regionOfInterest = region }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return OCRTextFormatter.normalize(([text].compactMap { $0 }) + (request.results ?? []).compactMap { $0.payloadStringValue })
        } catch { return text }
    }
}
