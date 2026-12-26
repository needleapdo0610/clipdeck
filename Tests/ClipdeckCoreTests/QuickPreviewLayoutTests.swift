import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Quick preview layout")
struct QuickPreviewLayoutTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 945)
    let drawer = CGRect(x: 300, y: 0, width: 912, height: 306)

    @Test("Tall images fit above the drawer with their aspect ratio")
    func tallImage() {
        let frame = QuickPreviewLayout.frame(imageSize: CGSize(width: 847, height: 921), drawerFrame: drawer, visibleFrame: screen)
        #expect(frame.width <= 640 && frame.height <= 500)
        let ratio = (frame.width - QuickPreviewLayout.chromeWidth) / (frame.height - QuickPreviewLayout.chromeHeight)
        #expect(abs(ratio - 847.0 / 921.0) < 0.001)
        checkPlacement(frame, drawer: drawer, screen: screen)
    }

    @Test("Wide and small images use a fitting panel")
    func imageSizes() {
        let wide = QuickPreviewLayout.frame(imageSize: CGSize(width: 4000, height: 600), drawerFrame: drawer, visibleFrame: screen)
        #expect(wide.width <= 640 && wide.height < wide.width)
        let small = QuickPreviewLayout.frame(imageSize: CGSize(width: 80, height: 60), drawerFrame: drawer, visibleFrame: screen)
        #expect(small.size == CGSize(width: 340, height: 200))
        #expect(small.width >= 80 + QuickPreviewLayout.chromeWidth)
        #expect(small.height >= 60 + QuickPreviewLayout.chromeHeight)
        checkPlacement(wide, drawer: drawer, screen: screen)
        checkPlacement(small, drawer: drawer, screen: screen)
    }

    @Test("Small screens and limited space above the drawer constrain the panel")
    func smallScreen() {
        let screen = CGRect(x: 100, y: 50, width: 1024, height: 640)
        let drawer = CGRect(x: 50, y: 50, width: 400, height: 306)
        let frame = QuickPreviewLayout.frame(imageSize: CGSize(width: 847, height: 921), drawerFrame: drawer, visibleFrame: screen)
        #expect(frame.width <= screen.width * 0.58)
        #expect(frame.height <= screen.height * 0.58)
        checkPlacement(frame, drawer: drawer, screen: screen)
    }

    @Test("Text previews and OCR fit within the available space")
    func textAndOCR() {
        let text = QuickPreviewLayout.frame(imageSize: nil, drawerFrame: drawer, visibleFrame: screen)
        #expect(text.size == CGSize(width: 580, height: 360))
        checkPlacement(text, drawer: drawer, screen: screen)
        let image = QuickPreviewLayout.frame(imageSize: CGSize(width: 847, height: 921), extraContentHeight: 64, drawerFrame: drawer, visibleFrame: screen)
        let ratio = (image.width - QuickPreviewLayout.chromeWidth) / (image.height - QuickPreviewLayout.chromeHeight - 64)
        #expect(abs(ratio - 847.0 / 921.0) < 0.001)
        checkPlacement(image, drawer: drawer, screen: screen)
        let highDrawer = CGRect(x: 1000, y: 500, width: 600, height: 300)
        let constrained = QuickPreviewLayout.frame(imageSize: nil, drawerFrame: highDrawer, visibleFrame: screen)
        #expect(constrained.height <= screen.maxY - 12 - (highDrawer.maxY + 12))
        checkPlacement(constrained, drawer: highDrawer, screen: screen)
    }

    private func checkPlacement(_ frame: CGRect, drawer: CGRect, screen: CGRect) {
        #expect(frame.minX >= screen.minX + 12)
        #expect(frame.maxX <= screen.maxX - 12)
        #expect(frame.minY >= screen.minY + 12)
        #expect(frame.maxY <= screen.maxY - 12)
        #expect(frame.minY >= drawer.maxY + 12)
    }
}
