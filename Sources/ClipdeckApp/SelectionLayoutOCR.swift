import AppKit
import ScreenCaptureKit
import Vision
import ClipdeckCore

/// Reads the on-screen layout of a text selection by capturing its bounds and running Vision OCR,
/// so tables and lists can be reconstructed from the observation boxes.
enum SelectionLayoutOCR {
    /// `bounds` is in AppKit screen coordinates.
    static func fragments(in bounds: NSRect) async -> [OCRFragment]? {
        guard bounds.width > 8, bounds.height > 8 else { return nil }
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(bounds) }) else { return nil }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        // Leave out Clipdeck's own windows (the progress HUD).
        let own = content.windows.filter { $0.owningApplication?.processID == getpid() }
        let config = SCStreamConfiguration()
        let mode = CGDisplayCopyDisplayMode(displayID)
        config.width = mode?.pixelWidth ?? display.width
        config.height = mode?.pixelHeight ?? display.height
        config.showsCursor = false
        let filter = SCContentFilter(display: display, excludingWindows: own)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }

        let scale = CGFloat(image.width) / screen.frame.width
        let pad: CGFloat = 6
        let local = bounds.insetBy(dx: -pad, dy: -pad)
        let crop = CGRect(
            x: (local.minX - screen.frame.minX) * scale,
            y: (screen.frame.maxY - local.maxY) * scale,
            width: local.width * scale,
            height: local.height * scale
        ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !crop.isEmpty, let cropped = image.cropping(to: crop) else { return nil }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
                guard (try? handler.perform([request])) != nil, let results = request.results else {
                    continuation.resume(returning: nil)
                    return
                }
                let fragments = results.compactMap { observation -> OCRFragment? in
                    guard let text = observation.topCandidates(1).first?.string else { return nil }
                    return OCRFragment(text: text, box: observation.boundingBox)
                }
                continuation.resume(returning: fragments)
            }
        }
    }
}
