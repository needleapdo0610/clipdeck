import AppKit
import ScreenCaptureKit

/// Captures full-resolution frozen frames of the given screens in memory, in parallel.
enum ScreenSnapshot {
    static func capture(screens: [NSScreen], excludingWindowIDs: Set<CGWindowID>) async -> [CGImage?] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return [CGImage?](repeating: nil, count: screens.count)
        }
        let excluded = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let displayIDs = screens.map { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
        return await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, displayID) in displayIDs.enumerated() {
                guard let displayID, let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }
                group.addTask {
                    let configuration = SCStreamConfiguration()
                    let mode = CGDisplayCopyDisplayMode(displayID)
                    configuration.width = mode?.pixelWidth ?? display.width
                    configuration.height = mode?.pixelHeight ?? display.height
                    configuration.showsCursor = false
                    configuration.captureResolution = .best
                    let filter = SCContentFilter(display: display, excludingWindows: excluded)
                    return (index, try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration))
                }
            }
            var images = [CGImage?](repeating: nil, count: screens.count)
            for await (index, image) in group { images[index] = image }
            return images
        }
    }
}
