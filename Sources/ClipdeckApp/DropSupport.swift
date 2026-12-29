import AppKit
import ClipdeckCore

/// Content parsed from an incoming drag.
struct DropContents {
    var fileURLs: [URL] = []
    var imageData: Data?
    var text: String?
    var clipID: String?

    var isEmpty: Bool { fileURLs.isEmpty && imageData == nil && (text ?? "").isEmpty && clipID == nil }
}

enum DropReader {
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [
        .clipdeckClipID,
        .fileURL,
        NSPasteboard.PasteboardType("com.compuserve.gif"),
        .png,
        .tiff,
        .URL,
        .string
    ]

    static func read(_ pb: NSPasteboard) -> DropContents {
        var c = DropContents()
        c.clipID = pb.string(forType: .clipdeckClipID)
        if c.clipID != nil { return c }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            c.fileURLs = urls
        }
        if c.fileURLs.isEmpty {
            let gif = NSPasteboard.PasteboardType("com.compuserve.gif")
            if let d = pb.data(forType: gif), MediaFormat.detect(d) == .gif {
                c.imageData = d
            } else if let d = pb.data(forType: .png), !d.isEmpty {
                c.imageData = d
            } else if let d = pb.data(forType: .tiff), !d.isEmpty {
                c.imageData = d
            }
        }
        if c.fileURLs.isEmpty && c.imageData == nil {
            if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.text = s
            } else if let u = pb.string(forType: .URL) {
                c.text = u
            }
        }
        return c
    }
}

protocol DrawerDropDelegate: AnyObject {
    /// pinboardID nil means the drawer body (use the active pinboard, if any).
    func drawerDropTargetPinboard(forPill pillPinboardID: String?) -> String?
    func drawerPerformDrop(_ contents: DropContents, pinboardID: String?) -> Bool
    /// A card dropped onto another card of the open pinboard; returns false when it is not a reorder.
    func drawerReorderDrop(clipID: String, at windowPoint: NSPoint) -> Bool
    func drawerDropHighlightChanged(_ highlighted: Bool)
}

/// Transparent host view that accepts external drops anywhere in the drawer.
final class DrawerDropHostView: FirstClickView {
    weak var dropDelegate: DrawerDropDelegate?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(DropReader.acceptedTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let c = DropReader.read(sender.draggingPasteboard)
        guard !c.isEmpty else { return [] }
        dropDelegate?.drawerDropHighlightChanged(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        DropReader.read(sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropDelegate?.drawerDropHighlightChanged(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropDelegate?.drawerDropHighlightChanged(false)
        let c = DropReader.read(sender.draggingPasteboard)
        guard !c.isEmpty else { return false }
        if let clipID = c.clipID, dropDelegate?.drawerReorderDrop(clipID: clipID, at: sender.draggingLocation) == true {
            return true
        }
        return dropDelegate?.drawerPerformDrop(c, pinboardID: dropDelegate?.drawerDropTargetPinboard(forPill: nil)) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        dropDelegate?.drawerDropHighlightChanged(false)
    }
}
