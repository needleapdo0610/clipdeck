
import ClipdeckCore
import Foundation
import Testing

/// Minimal 2-frame GIF89a (1x1 pixels), used to verify byte-exact GIF preservation.
func makeTwoFrameGIF() -> Data {
    var b: [UInt8] = []
    b += Array("GIF89a".utf8)
    b += [1, 0, 1, 0, 0x80, 0, 0]          // logical screen, global color table (2 colors)
    b += [0, 0, 0, 255, 255, 255]          // palette
    func frame(_ colorIndex: UInt8) -> [UInt8] {
        var f: [UInt8] = [0x21, 0xF9, 4, 0, 10, 0, 0, 0]   // graphics control
        f += [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0]             // image descriptor
        f += [2, 2, 0x44, colorIndex == 0 ? 0x01 : 0x09, 0] // LZW data
        return f
    }
    b += frame(0)
    b += frame(1)
    b += [0x3B]
    return Data(b)
}

let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

@Suite("DragAndDropAndGIF")
struct DragAndDropTests {
    func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdeck-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func types(_ payload: DragPayload) -> [String] { payload.types }

    func stringValue(_ payload: DragPayload, _ type: String) -> String? {
        for rep in payload.items.first ?? [] where rep.type == type {
            if case .string(let s) = rep.value { return s }
        }
        return nil
    }

    @Test("GIF magic and frame count are detected")
    func gifDetection() {
        let gif = makeTwoFrameGIF()
        #expect(MediaFormat.detect(gif) == .gif)
        #expect(MediaFormat.gifFrameCount(gif) == 2)
        #expect(MediaFormat.detect(tinyPNG) == .png)
        #expect(MediaFormat.gif.pasteboardType == "com.compuserve.gif")
        #expect(MediaFormat.gif.mimeType == "image/gif")
    }

    @Test("GIF import preserves original bytes and marks the clip as GIF")
    func gifPreservation() throws {
        let store = try DatabaseStore(path: ":memory:")
        let dir = tempDir()
        let importer = ClipImporter(store: store, mediaDirectory: dir)
        let gif = makeTwoFrameGIF()
        let clip = try #require(try importer.importImageData(gif, pinboardID: nil))
        #expect(clip.kind == .image)
        #expect(clip.isGIF)
        let path = try #require(clip.imagePath)
        #expect(path.hasSuffix(".gif"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == gif)
    }

    @Test("Drag payloads cover text, code, color, link, image, GIF, and files")
    func dragPayloads() throws {
        let dir = tempDir()
        let pngURL = dir.appendingPathComponent("meme.png")
        try tinyPNG.write(to: pngURL)
        let gifURL = dir.appendingPathComponent("meme.gif")
        let gif = makeTwoFrameGIF()
        try gif.write(to: gifURL)
        let docURL = dir.appendingPathComponent("notes.txt")
        try "hello".write(to: docURL, atomically: true, encoding: .utf8)

        let text = ClipItem(kind: .text, contentHash: "t", textContent: "hello world", title: "hello world")
        #expect(types(DragPayloadBuilder.payload(for: text)).contains("public.utf8-plain-text"))

        let code = ClipItem(kind: .code, contentHash: "c", textContent: "let x = 1", title: "let x = 1")
        #expect(stringValue(DragPayloadBuilder.payload(for: code), "public.utf8-plain-text") == "let x = 1")

        let color = ClipItem(kind: .color, contentHash: "k", textContent: "#88C0D0", title: "#88C0D0")
        #expect(stringValue(DragPayloadBuilder.payload(for: color), "public.utf8-plain-text") == "#88C0D0")

        let link = ClipItem(kind: .link, contentHash: "l", textContent: "https://swift.org", title: "swift.org")
        let linkPayload = DragPayloadBuilder.payload(for: link)
        #expect(stringValue(linkPayload, "public.url") == "https://swift.org")
        #expect(stringValue(linkPayload, "public.utf8-plain-text") == "https://swift.org")

        let image = ClipItem(kind: .image, contentHash: "i", textContent: "Image", title: "Image", imagePath: pngURL.path)
        let imagePayload = DragPayloadBuilder.payload(for: image)
        #expect(types(imagePayload).contains("public.file-url"))
        #expect(types(imagePayload).contains("public.png"))
        #expect(stringValue(imagePayload, "public.file-url") == pngURL.absoluteString)

        let gifClip = ClipItem(kind: .image, contentHash: "g", textContent: "GIF", title: "GIF", imagePath: gifURL.path)
        let gifPayload = DragPayloadBuilder.payload(for: gifClip)
        #expect(types(gifPayload).contains("public.file-url"))
        #expect(types(gifPayload).contains("com.compuserve.gif"))
        let gifRep = gifPayload.items[0].first { $0.type == "com.compuserve.gif" }
        #expect(gifRep?.value == .data(gif))

        let file = ClipItem(kind: .file, contentHash: "f", textContent: docURL.path, title: "notes.txt", filePaths: [docURL.path])
        let filePayload = DragPayloadBuilder.payload(for: file)
        #expect(stringValue(filePayload, "public.file-url") == docURL.absoluteString)

        let multi = ClipItem(kind: .file, contentHash: "m", textContent: "", title: "two", filePaths: [docURL.path, pngURL.path])
        #expect(DragPayloadBuilder.payload(for: multi).items.count == 2)
    }

    @Test("Batch drag-in of images and GIFs stashes them in the MEMES pinboard")
    func batchDropToMemes() throws {
        let store = try DatabaseStore(path: ":memory:")
        let dir = tempDir()
        let media = dir.appendingPathComponent("Media")
        let memes = try #require(try ClipImporter.ensureMemesPinboard(in: store))
        #expect(memes.name == "MEMES")
        #expect(try ClipImporter.ensureMemesPinboard(in: store)?.id == memes.id)

        let a = dir.appendingPathComponent("a.png")
        try tinyPNG.write(to: a)
        let b = dir.appendingPathComponent("b.gif")
        try makeTwoFrameGIF().write(to: b)
        let c = dir.appendingPathComponent("c.txt")
        try "notes".write(to: c, atomically: true, encoding: .utf8)

        let importer = ClipImporter(store: store, mediaDirectory: media)
        let imported = try importer.importFiles([a, b, c], pinboardID: memes.id)
        #expect(imported.count == 3)

        // Originals can disappear; durable copies remain.
        try FileManager.default.removeItem(at: a)
        try FileManager.default.removeItem(at: b)

        let stashed = try store.fetchClips(query: ClipQuery(pinboardID: memes.id))
        #expect(stashed.count == 3)
        let images = stashed.filter { $0.kind == .image }
        #expect(images.count == 2)
        for img in images {
            #expect(FileManager.default.fileExists(atPath: img.imagePath ?? ""))
        }
        #expect(images.contains { $0.isGIF })

        let gifs = try store.fetchClips(query: ClipQuery(gifOnly: true))
        #expect(gifs.count == 1)
        #expect(gifs.first?.isGIF == true)

        // Pinned memes survive retention pruning.
        try store.pruneToLimit(0)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: memes.id)).count == 3)
    }
}
