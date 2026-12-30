import ClipdeckCore
import AppKit

/// Site icon for link cards. Shows a monogram immediately, then swaps in the cached favicon.
/// Favicons are fetched off the main thread with a short timeout and cached on disk.
final class FaviconView: NSView {
    private let imageView = NSImageView()
    private let monogram = NSTextField(labelWithString: "")
    private let host: String

    init(host: String) {
        self.host = host.lowercased()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NordTheme.frostCyan.withAlphaComponent(0.16).cgColor
        layer?.masksToBounds = true

        let letter = self.host.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "@"
        monogram.stringValue = letter
        monogram.font = NordTheme.sansFont(size: 10.5, weight: .semibold)
        monogram.textColor = NordTheme.primaryText
        monogram.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isHidden = true
        addSubview(monogram)
        addSubview(imageView)
        NSLayoutConstraint.activate([
            monogram.centerXAnchor.constraint(equalTo: centerXAnchor),
            monogram.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        FaviconCache.shared.icon(for: self.host) { [weak self] image in
            guard let self, let image else { return }
            self.imageView.image = image
            self.imageView.isHidden = false
            self.monogram.isHidden = true
            // A light tile keeps dark website icons, such as GitHub's, visible in dark mode.
            self.hasWebsiteIcon = true
            self.updateIconBackground()
        }
    }

    private var hasWebsiteIcon = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateIconBackground()
    }

    private func updateIconBackground() {
        guard hasWebsiteIcon else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1) : NSColor.clear).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

final class FaviconCache: @unchecked Sendable {
    static let shared = FaviconCache()
    private let queue = DispatchQueue(label: "io.clipdeck.favicons", qos: .utility)
    private var memory: [String: NSImage] = [:]
    private var failed: [String: Date] = [:]
    private var waiting: [String: [(NSImage?) -> Void]] = [:]

    private var directory: URL {
        let dir = ClipdeckPaths.mediaDirectory.deletingLastPathComponent().appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func icon(for host: String, completion: @escaping (NSImage?) -> Void) {
        guard !host.isEmpty, host.contains("."), !host.contains("/") else { completion(nil); return }
        queue.async {
            if let hit = self.memory[host] {
                DispatchQueue.main.async { completion(hit) }
                return
            }
            let file = self.directory.appendingPathComponent(host.replacingOccurrences(of: ":", with: "_") + ".png")
            if let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
                self.memory[host] = image
                DispatchQueue.main.async { completion(image) }
                return
            }
            if let at = self.failed[host], Date().timeIntervalSince(at) < 3600 {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            if self.waiting[host] != nil {
                self.waiting[host]?.append(completion)
                return
            }
            self.waiting[host] = [completion]
            self.fetch(host: host, file: file)
        }
    }

    private func fetch(host: String, file: URL) {
        guard let url = URL(string: "https://\(host)/favicon.ico") else { finish(host, nil); return }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.cachePolicy = .returnCacheDataElseLoad
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            self.queue.async {
                var image: NSImage?
                if let data, (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                   data.count < 512_000, let decoded = NSImage(data: data), decoded.size.width > 0 {
                    image = decoded
                    if let tiff = decoded.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: file)
                    }
                }
                self.finish(host, image)
            }
        }
        task.resume()
    }

    private func finish(_ host: String, _ image: NSImage?) {
        if let image { memory[host] = image } else { failed[host] = Date() }
        let callbacks = waiting[host] ?? []
        waiting[host] = nil
        DispatchQueue.main.async { callbacks.forEach { $0(image) } }
    }
}
