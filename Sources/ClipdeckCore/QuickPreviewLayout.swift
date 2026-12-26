import Foundation

public enum QuickPreviewLayout {
    public static let maxWidth: CGFloat = 640
    public static let maxHeight: CGFloat = 500
    public static let screenFraction: CGFloat = 0.58
    public static let chromeWidth: CGFloat = 32
    public static let chromeHeight: CGFloat = 71

    /// Returns a frame above the drawer, centered on it and clamped to the visible screen.
    public static func frame(imageSize: CGSize?, extraContentHeight: CGFloat = 0, drawerFrame: CGRect, visibleFrame: CGRect) -> CGRect {
        let margin: CGFloat = 12
        let bottom = drawerFrame.maxY + margin
        let widthLimit = max(0, min(maxWidth, screenFraction * visibleFrame.width, visibleFrame.width - 2 * margin))
        let heightLimit = max(0, min(maxHeight, screenFraction * visibleFrame.height, visibleFrame.height - 2 * margin, visibleFrame.maxY - margin - bottom))

        let size: CGSize
        if let imageSize, imageSize.width > 0, imageSize.height > 0 {
            let extra = max(0, extraContentHeight)
            let availableWidth = max(0, widthLimit - chromeWidth)
            let availableHeight = max(0, heightLimit - chromeHeight - extra)
            let scale = min(1, availableWidth / imageSize.width, availableHeight / imageSize.height)
            size = CGSize(
                width: min(widthLimit, max(340, imageSize.width * scale + chromeWidth)),
                height: min(heightLimit, max(200, imageSize.height * scale + chromeHeight + extra))
            )
        } else {
            size = CGSize(width: min(580, widthLimit), height: min(360, heightLimit))
        }

        let x = max(visibleFrame.minX + margin, min(drawerFrame.midX - size.width / 2, visibleFrame.maxX - margin - size.width))
        let y = max(visibleFrame.minY + margin, min(bottom, visibleFrame.maxY - margin - size.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}
