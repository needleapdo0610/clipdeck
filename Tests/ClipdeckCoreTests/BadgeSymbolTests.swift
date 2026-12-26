import Testing
@testable import ClipdeckCore

@Suite("Clip badge symbols")
struct BadgeSymbolTests {
    @Test(arguments: [
        (ClipKind.text, "text.alignleft"), (.link, "link"),
        (.code, "chevron.left.forwardslash.chevron.right"), (.image, "photo"),
        (.color, "paintpalette"), (.file, "doc")
    ])
    func kindSymbol(kind: ClipKind, symbol: String) {
        let item = ClipItem(kind: kind, contentHash: "hash", textContent: "", title: "")
        #expect(item.badgeSymbolName == symbol)
    }

    @Test func gifSymbol() {
        let item = ClipItem(kind: .image, contentHash: "hash", textContent: "", title: "", imagePath: "clip.GIF")
        #expect(item.badgeSymbolName == "play.rectangle")
    }
}
