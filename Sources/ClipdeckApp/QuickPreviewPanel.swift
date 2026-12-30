import AppKit
import AVFoundation
import AVKit
import ClipdeckCore
import QuickLookUI

private final class DraggablePreviewImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
}

private final class KeyPreviewPanel: NSPanel { override var canBecomeKey: Bool { true } }

public final class QuickPreviewPanelController {
    private var panel: NSPanel?
    private var activePlayer: AVPlayer?
    private var activeQLView: QLPreviewView?
    private var webPreviewController: WebPreviewWindowController?
    public var isVisible: Bool { panel?.isVisible == true }
    public var keyPanel: NSPanel? { panel }

    public func toggle(for item: ClipItem, above drawerFrame: NSRect, onOpen: (() -> Void)? = nil, onEdit: (() -> Void)? = nil, onOCR: (() -> Void)? = nil, onRename: (() -> Void)? = nil, onPin: (() -> Void)? = nil, onEditLink: (() -> Void)? = nil, onCopy: @escaping () -> Void, onPaste: @escaping () -> Void) {
        if isVisible {
            dismiss()
            return
        }
        show(for: item, above: drawerFrame, onOpen: onOpen, onEdit: onEdit, onOCR: onOCR, onRename: onRename, onPin: onPin, onEditLink: onEditLink, onCopy: onCopy, onPaste: onPaste)
    }

    public func show(for item: ClipItem, above drawerFrame: NSRect, onOpen: (() -> Void)? = nil, onEdit: (() -> Void)? = nil, onOCR: (() -> Void)? = nil, onRename: (() -> Void)? = nil, onPin: (() -> Void)? = nil, onEditLink: (() -> Void)? = nil, onCopy: @escaping () -> Void, onPaste: @escaping () -> Void) {
        dismiss()
        let image: NSImage?
        if item.kind == .image, let path = item.imagePath ?? item.thumbnailPath {
            image = NSImage(contentsOfFile: path)
        } else {
            image = nil
        }
        let imageSize = image.map { img in
            if let bitmap = img.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
               bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 {
                return CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
            }
            return img.size
        }
        let hasOCR = image != nil && !(item.ocrText?.isEmpty ?? true)
        // The drawer extends 2pt below its display, which can overlap the display underneath.
        let drawerCenter = NSPoint(x: drawerFrame.midX, y: drawerFrame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(drawerCenter) }
            ?? NSScreen.screens.first { $0.frame.intersects(drawerFrame) }
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: drawerFrame.minX, y: drawerFrame.minY, width: max(drawerFrame.width, 640), height: drawerFrame.height + 524)
        let rect = QuickPreviewLayout.frame(imageSize: imageSize, extraContentHeight: hasOCR ? 64 : 0, drawerFrame: drawerFrame, visibleFrame: visibleFrame)

        let p = KeyPreviewPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.contentMinSize = rect.size
        p.contentMaxSize = rect.size
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let glass = GlassSurfaceView(cornerRadius: 18)
        glass.frame = NSRect(origin: .zero, size: rect.size)
        p.contentView = glass

        let content = glass.contentContainer

        let titleLbl = NSTextField(labelWithString: "")
        titleLbl.attributedStringValue = NordTheme.trackedMicroLabel("\(item.isGIF ? "GIF" : item.badgeLabel) · \(item.statsSummary)", color: NordTheme.glassForeground, size: 10)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let pasteBtn = CapsulePillButton(title: "Paste ⏎", accentHex: item.kind.accentHex, mono: true, fontSize: 10.5)
        pasteBtn.isSelected = true
        pasteBtn.onClick = { [weak self] in
            self?.dismiss()
            onPaste()
        }

        let copyBtn = CircularGlassButton(symbolName: "doc.on.doc", size: 24, iconPointSize: 10, tooltip: "Copy to clipboard")
        let copiedLabel = NSTextField(labelWithString: "Copied")
        copiedLabel.font = NordTheme.monoFont(size: 10)
        copiedLabel.textColor = .systemGreen
        copiedLabel.isHidden = true
        copiedLabel.translatesAutoresizingMaskIntoConstraints = false
        var copyGeneration = 0
        copyBtn.onClick = { [weak copyBtn, weak copiedLabel] in
            onCopy()
            copyBtn?.showCopied()
            copiedLabel?.isHidden = false
            copyGeneration += 1
            let generation = copyGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak copiedLabel] in
                if copyGeneration == generation { copiedLabel?.isHidden = true }
            }
        }

        let closeBtn = CircularGlassButton(symbolName: "xmark", size: 24, iconPointSize: 10, tooltip: "Close (Esc)")
        closeBtn.onClick = { [weak self] in self?.dismiss() }

        content.addSubview(titleLbl)
        content.addSubview(pasteBtn)
        content.addSubview(copyBtn)
        content.addSubview(copiedLabel)
        content.addSubview(closeBtn)
        var copyTrailingAnchor = pasteBtn.leadingAnchor
        if let onOpen {
            let openBtn = CircularGlassButton(symbolName: "arrow.up.right.square", size: 24, iconPointSize: 10, tooltip: "Open in Browser (⌘O)")
            openBtn.onClick = { [weak self] in
                self?.dismiss()
                onOpen()
            }
            content.addSubview(openBtn)
            NSLayoutConstraint.activate([
                openBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
                openBtn.trailingAnchor.constraint(equalTo: pasteBtn.leadingAnchor, constant: -8)
            ])
            copyTrailingAnchor = openBtn.leadingAnchor
        }
        if item.kind == .image {
            for (symbol, tooltip, callback) in [("pencil", "Edit / Annotate", onEdit), ("text.viewfinder", "Copy Text (OCR)", onOCR)] {
                let button = CircularGlassButton(symbolName: symbol, size: 24, iconPointSize: 10, tooltip: tooltip)
                button.onClick = { [weak self] in self?.dismiss(); callback?() }
                content.addSubview(button)
                NSLayoutConstraint.activate([button.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor), button.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8)])
                copyTrailingAnchor = button.leadingAnchor
            }
        }
        // #38 Shared-style preview actions: Share, Pin, Rename, and #32 Web Preview
        let shareBtn = CircularGlassButton(symbolName: "square.and.arrow.up", size: 24, iconPointSize: 10, tooltip: "Share")
        shareBtn.onClick = { [weak shareBtn] in
            guard let anchor = shareBtn else { return }
            let items: [Any]
            switch SharePayloadBuilder.payload(for: item) {
            case .text(let s): items = [s]
            case .url(let u): items = [u]
            case .imageFile(let u): items = [NSImage(contentsOf: u) ?? u]
            case .files(let urls): items = urls
            case .empty: items = []
            }
            guard !items.isEmpty else { FloatingToast.show("Nothing available to share"); return }
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
        content.addSubview(shareBtn)
        NSLayoutConstraint.activate([shareBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor), shareBtn.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8)])
        copyTrailingAnchor = shareBtn.leadingAnchor

        if let onPin {
            let pinBtn = CircularGlassButton(symbolName: item.isPinned ? "pin.fill" : "pin", size: 24, iconPointSize: 10, tooltip: "Pin / Unpin")
            pinBtn.onClick = { [weak self] in self?.dismiss(); onPin() }
            content.addSubview(pinBtn)
            NSLayoutConstraint.activate([pinBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor), pinBtn.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8)])
            copyTrailingAnchor = pinBtn.leadingAnchor
        }
        if let onRename {
            let renameBtn = CircularGlassButton(symbolName: "pencil.line", size: 24, iconPointSize: 10, tooltip: "Rename / Labels (⌘R)")
            renameBtn.onClick = { [weak self] in self?.dismiss(); onRename() }
            content.addSubview(renameBtn)
            NSLayoutConstraint.activate([renameBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor), renameBtn.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8)])
            copyTrailingAnchor = renameBtn.leadingAnchor
        }
        if item.kind == .link, WebPreviewPolicy.allowedURL(from: item.textContent) != nil {
            let webBtn = CircularGlassButton(symbolName: "globe", size: 24, iconPointSize: 10, tooltip: "Open Web Preview")
            webBtn.onClick = { [weak self] in
                guard let self else { return }
                let ctrl = WebPreviewWindowController(urlString: item.textContent, onEditURL: onEditLink)
                self.webPreviewController = ctrl
                ctrl?.showWindow(nil)
            }
            content.addSubview(webBtn)
            NSLayoutConstraint.activate([webBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor), webBtn.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8)])
            copyTrailingAnchor = webBtn.leadingAnchor
        }

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NordTheme.hairline.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(divider)

        let bodyView: NSView
        let route = PreviewRouter.route(for: item)
        if case .audioVideo(let mediaURL) = route {
            let player = AVPlayer(url: mediaURL)
            activePlayer = player
            let playerView = AVPlayerView()
            playerView.player = player
            playerView.controlsStyle = .inline
            bodyView = playerView
        } else if case .pdf(let fileURL) = route {
            let ql = QLPreviewView(frame: .zero, style: .normal)
            ql?.autostarts = true
            ql?.previewItem = fileURL as NSURL
            activeQLView = ql
            bodyView = ql ?? NSTextField(labelWithString: fileURL.lastPathComponent)
        } else if case .quickLookFile(let fileURL) = route {
            let ql = QLPreviewView(frame: .zero, style: .normal)
            ql?.autostarts = true
            ql?.previewItem = fileURL as NSURL
            activeQLView = ql
            bodyView = ql ?? NSTextField(labelWithString: fileURL.lastPathComponent)
        } else if case .missingFile(let missingPath, let fallbackText) = route {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            let banner = NSTextField(wrappingLabelWithString: "File not found on disk: \(URL(fileURLWithPath: missingPath).lastPathComponent)")
            banner.font = NordTheme.sansFont(size: 12, weight: .semibold)
            banner.textColor = .systemOrange
            let pathLabel = NSTextField(wrappingLabelWithString: fallbackText)
            pathLabel.font = NordTheme.monoFont(size: 11)
            pathLabel.textColor = NordTheme.secondaryText
            stack.addArrangedSubview(banner)
            stack.addArrangedSubview(pathLabel)
            bodyView = stack
        } else if let img = image {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .width
            stack.spacing = 10
            let iv = DraggablePreviewImageView(image: img)
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.animates = item.isGIF
            for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                iv.setContentHuggingPriority(.defaultLow, for: orientation)
                iv.setContentCompressionResistancePriority(.defaultLow, for: orientation)
            }
            stack.addArrangedSubview(iv)
            if let ocr = item.ocrText, !ocr.isEmpty {
                let ocrLbl = NSTextField(wrappingLabelWithString: "OCR: \(ocr)")
                ocrLbl.font = NordTheme.monoFont(size: 11)
                ocrLbl.textColor = NordTheme.secondaryText
                ocrLbl.maximumNumberOfLines = 4
                ocrLbl.setContentHuggingPriority(.defaultHigh, for: .vertical)
                ocrLbl.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
                ocrLbl.heightAnchor.constraint(lessThanOrEqualToConstant: 54).isActive = true
                stack.addArrangedSubview(ocrLbl)
            }
            bodyView = stack
        } else {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            let tv = NSTextView()
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 4, height: 6)
            if item.kind == .code {
                tv.textStorage?.setAttributedString(NordTheme.highlightCode(item.textContent, fontSize: 12))
            } else {
                tv.font = item.kind == .link || item.kind == .color ? NordTheme.monoFont(size: 13) : NordTheme.sansFont(size: 13)
                tv.textColor = NordTheme.primaryText
                tv.string = item.textContent
            }
            tv.autoresizingMask = [.width]
            scroll.documentView = tv
            bodyView = scroll
        }
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bodyView)

        NSLayoutConstraint.activate([
            titleLbl.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            titleLbl.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),

            closeBtn.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),

            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: copiedLabel.leadingAnchor, constant: -8),
            copiedLabel.centerYAnchor.constraint(equalTo: copyBtn.centerYAnchor),
            copiedLabel.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -5),
            copyBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            copyBtn.trailingAnchor.constraint(equalTo: copyTrailingAnchor, constant: -8),
            pasteBtn.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            pasteBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),

            divider.topAnchor.constraint(equalTo: closeBtn.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),

            bodyView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 10),
            bodyView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bodyView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bodyView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])

        p.orderFront(nil)
        if p.frame != rect {
            p.setFrame(rect, display: true)
        }
        panel = p
    }

    public func contains(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(point)
    }

    public func dismiss() {
        activePlayer?.pause()
        activePlayer?.replaceCurrentItem(with: nil)
        activePlayer = nil
        activeQLView?.close()
        activeQLView = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
