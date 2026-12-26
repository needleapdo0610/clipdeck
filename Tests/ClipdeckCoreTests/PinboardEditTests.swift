
import Foundation
import Testing
@testable import ClipdeckCore

@Suite("PinboardEditing")
struct PinboardEditTests {
    @Test("Pinboards can be renamed, recolored, reordered, and deleted without deleting clips")
    func editPinboards() throws {
        let store = try DatabaseStore(path: ":memory:")
        try ClipImporter.seedDefaultPinboards(in: store)
        let boards = try store.listPinboards()
        #expect(boards.map(\.name) == ["SNIPPETS", "MEMES"])

        try store.renamePinboard(id: boards[0].id, name: "Code")
        try store.setPinboardColor(id: boards[0].id, colorHex: "#A3BE8C")
        var edited = try store.listPinboards()
        #expect(edited[0].name == "Code")
        #expect(edited[0].colorHex == "#A3BE8C")

        try store.movePinboard(id: edited[1].id, by: -1)
        edited = try store.listPinboards()
        #expect(edited.map(\.name) == ["MEMES", "Code"])
        #expect(edited.map(\.sortOrder) == [0, 1])

        let clip = ClipItem(
            kind: .text,
            contentHash: "pin-edit",
            textContent: "keep me",
            title: "keep me",
            subtitle: "",
            byteSize: 7
        )
        let saved = try store.insertOrBump(clip)
        try store.assign(clipID: saved.id, toPinboard: edited[0].id)
        try store.deletePinboard(id: edited[0].id)
        #expect(try store.listPinboards().map(\.name) == ["Code"])
        #expect(try store.fetchClips(query: ClipQuery()).contains { $0.id == saved.id })
    }

    @Test("Deleted default pinboards do not come back after re-seed")
    func deletedDefaultsStayDeleted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("clipdeck.sqlite").path
        do {
            let store = try DatabaseStore(path: path)
            try ClipImporter.seedDefaultPinboards(in: store)
            let boards = try store.listPinboards()
            for board in boards {
                try store.deletePinboard(id: board.id)
            }
            #expect(try store.listPinboards().isEmpty)
        }
        let reopened = try DatabaseStore(path: path)
        try ClipImporter.seedDefaultPinboards(in: reopened)
        _ = try ClipImporter.ensureMemesPinboard(in: reopened)
        #expect(try reopened.listPinboards().isEmpty)
        #expect(try reopened.metaValue(ClipImporter.seededDefaultsKey) == "1")
    }
}
