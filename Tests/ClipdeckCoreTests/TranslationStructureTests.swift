import Foundation
import CoreGraphics
import Testing
@testable import ClipdeckCore

struct TranslationStructureTests {
    private func frag(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat = 0.15, h: CGFloat = 0.06) -> OCRFragment {
        OCRFragment(text: text, box: CGRect(x: x, y: y, width: w, height: h))
    }

    @Test func testTableFromAlignedColumns() {
        // Three columns, three rows, given out of order.
        let fragments = [
            frag("B2", x: 0.4, y: 0.5), frag("A1", x: 0.05, y: 0.8), frag("C3", x: 0.75, y: 0.2),
            frag("C1", x: 0.75, y: 0.8), frag("A2", x: 0.05, y: 0.5), frag("B1", x: 0.4, y: 0.8),
            frag("A3", x: 0.05, y: 0.2), frag("B3", x: 0.4, y: 0.2), frag("C2", x: 0.75, y: 0.5)
        ]
        let structure = TranslationStructure.reconstruct(fragments)
        #expect(structure == .table([["A1", "B1", "C1"], ["A2", "B2", "C2"], ["A3", "B3", "C3"]]))
        #expect(structure.plainText == "A1\tB1\tC1\nA2\tB2\tC2\nA3\tB3\tC3")
        #expect(structure.html.contains("<td>B2</td>"))
    }

    @Test func testTableWithEmptyCell() {
        let fragments = [
            frag("Name", x: 0.05, y: 0.8), frag("Role", x: 0.5, y: 0.8),
            frag("Alex", x: 0.05, y: 0.5),
            frag("Sam", x: 0.05, y: 0.2), frag("Writer", x: 0.5, y: 0.2)
        ]
        #expect(TranslationStructure.reconstruct(fragments) == .table([["Name", "Role"], ["Alex", ""], ["Sam", "Writer"]]))
    }

    @Test func testListKeepsMarkers() {
        let fragments = [frag("• Apples", x: 0.05, y: 0.8, w: 0.5), frag("• Pears", x: 0.05, y: 0.6, w: 0.5), frag("1. Plums", x: 0.05, y: 0.4, w: 0.5)]
        let structure = TranslationStructure.reconstruct(fragments)
        #expect(structure == .list([("•", "Apples"), ("•", "Pears"), ("1.", "Plums")]))
        #expect(structure.plainText == "• Apples\n• Pears\n1. Plums")
    }

    @Test func testParagraphsSplitOnLargeGaps() {
        let fragments = [
            frag("First line", x: 0.05, y: 0.90, w: 0.8, h: 0.05),
            frag("continues here", x: 0.05, y: 0.83, w: 0.8, h: 0.05),
            frag("Second paragraph", x: 0.05, y: 0.60, w: 0.8, h: 0.05)
        ]
        #expect(TranslationStructure.reconstruct(fragments) == .paragraphs([["First line", "continues here"], ["Second paragraph"]]))
    }

    @Test func testPlainTextFallback() {
        #expect(TranslationStructure.reconstruct(plainText: "One\n\nTwo\nthree") == .paragraphs([["One"], ["Two", "three"]]))
        #expect(TranslationStructure.reconstruct(plainText: "A\tB\nC\tD") == .table([["A", "B"], ["C", "D"]]))
        #expect(TranslationStructure.reconstruct(plainText: "- x\n- y") == .list([("-", "x"), ("-", "y")]))
    }

    @Test func testReplacingUnitsKeepsShape() {
        let table = TextStructure.table([["a", "b"], ["c", "d"]])
        #expect(table.replacingUnits(["A", "B", "C", "D"]) == .table([["A", "B"], ["C", "D"]]))
    }
}
