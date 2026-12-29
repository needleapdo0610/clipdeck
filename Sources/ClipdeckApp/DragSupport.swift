import AppKit
import ClipdeckCore

extension NSPasteboard.PasteboardType {
    static let clipdeckClipID = NSPasteboard.PasteboardType(DragPayloadBuilder.clipIDType)
}

/// Converts a pure DragPayload into AppKit pasteboard writers.
enum DragWriters {
    static func pasteboardItems(for payload: DragPayload) -> [NSPasteboardItem] {
        payload.items.map { reps in
            let pbItem = NSPasteboardItem()
            for rep in reps {
                let type = NSPasteboard.PasteboardType(rep.type)
                switch rep.value {
                case .string(let s): pbItem.setString(s, forType: type)
                case .data(let d): pbItem.setData(d, forType: type)
                }
            }
            return pbItem
        }
    }

    /// Writes the payload to a pasteboard (used by paste so GIFs keep animation).
    static func write(_ payload: DragPayload, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects(pasteboardItems(for: payload))
    }
}

protocol ClipDragDelegate: AnyObject {
    func cardDragWillBegin(_ card: ClipCardView)
    func cardDragMoved(_ card: ClipCardView, to screenPoint: NSPoint)
    func cardDragEnded(_ card: ClipCardView, at screenPoint: NSPoint, operation: NSDragOperation)
}

extension ClipCardView: NSDraggingSource {
    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    public func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        dragDelegate?.cardDragMoved(self, to: screenPoint)
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        setDraggingPlaceholder(false)
        dragDelegate?.cardDragEnded(self, at: screenPoint, operation: operation)
    }

    /// Renders an upright 1:1 snapshot of the card for the drag image.
    func dragPreviewImage() -> NSImage {
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return NSImage(size: bounds.size)
        }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func setDraggingPlaceholder(_ active: Bool) {
        isDragPlaceholder = active
        if active {
            if placeholderOverlay == nil {
                let overlay = NSView(frame: bounds)
                overlay.wantsLayer = true
                overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
                overlay.layer?.cornerRadius = 14
                overlay.layer?.cornerCurve = .continuous
                overlay.layer?.borderWidth = 1.2
                overlay.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
                overlay.autoresizingMask = [.width, .height]
                addSubview(overlay)
                placeholderOverlay = overlay
            }
            placeholderOverlay?.isHidden = false
            for sub in subviews where sub !== placeholderOverlay { sub.alphaValue = 0.18 }
        } else {
            placeholderOverlay?.isHidden = true
            for sub in subviews where sub !== placeholderOverlay { sub.alphaValue = 1.0 }
        }
    }

    func beginCardDrag(with event: NSEvent) {
        let payload = DragPayloadBuilder.payload(for: item, includeRichText: includesRichTextOnDrag())
        let writers = DragWriters.pasteboardItems(for: payload)
        guard !writers.isEmpty else { return }

        let preview = dragPreviewImage()
        let location = convert(event.locationInWindow, from: nil)
        var frame = bounds
        // Keep the preview under the cursor at the same grab point, slightly lifted.
        frame.origin = NSPoint(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2)

        let draggingItems = writers.enumerated().map { idx, writer -> NSDraggingItem in
            let di = NSDraggingItem(pasteboardWriter: writer)
            di.setDraggingFrame(idx == 0 ? frame : NSRect(origin: frame.origin, size: .zero), contents: idx == 0 ? preview : nil)
            return di
        }

        dragDelegate?.cardDragWillBegin(self)
        setDraggingPlaceholder(true)
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .stack
    }
}
