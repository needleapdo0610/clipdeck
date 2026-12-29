import AppKit
import ClipdeckCore
import WebKit

/// In-app non-persistent HTTP/HTTPS web preview (#32).
public final class WebPreviewWindowController: NSWindowController, WKNavigationDelegate, NSWindowDelegate {
    private let webView: WKWebView
    private let statusLabel = NSTextField(labelWithString: "Loading…")
    private let spinner = NSProgressIndicator()
    private let urlLabel = NSTextField(labelWithString: "")
    private var currentURL: URL
    private let onEditURL: (() -> Void)?

    public init?(urlString: String, onEditURL: (() -> Void)? = nil) {
        guard let url = WebPreviewPolicy.allowedURL(from: urlString) else { return nil }
        self.currentURL = url
        self.onEditURL = onEditURL

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        self.webView = WKWebView(frame: .zero, configuration: cfg)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = url.host ?? "Web Preview"
        window.center()

        super.init(window: window)
        window.delegate = self
        webView.navigationDelegate = self
        buildUI(in: window)
        loadCurrentURL()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root

        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        urlLabel.stringValue = currentURL.absoluteString
        urlLabel.font = NordTheme.monoFont(size: 11)
        urlLabel.textColor = .secondaryLabelColor
        urlLabel.lineBreakMode = .byTruncatingMiddle
        urlLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NordTheme.sansFont(size: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let openExternalBtn = NSButton(title: "Open in Browser", target: self, action: #selector(openInBrowser))
        openExternalBtn.bezelStyle = .rounded
        openExternalBtn.controlSize = .small
        openExternalBtn.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(spinner)
        bar.addSubview(urlLabel)
        bar.addSubview(statusLabel)
        bar.addSubview(openExternalBtn)

        var trailingAnchor = openExternalBtn.leadingAnchor
        if onEditURL != nil {
            let editBtn = NSButton(title: "Edit URL", target: self, action: #selector(handleEditURL))
            editBtn.bezelStyle = .rounded
            editBtn.controlSize = .small
            editBtn.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(editBtn)
            NSLayoutConstraint.activate([
                editBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                editBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
            ])
            trailingAnchor = editBtn.leadingAnchor
        }

        webView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(webView)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 36),

            spinner.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            spinner.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            urlLabel.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
            urlLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            urlLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -8),

            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            openExternalBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            openExternalBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    private func loadCurrentURL() {
        spinner.startAnimation(nil)
        statusLabel.stringValue = "Loading…"
        webView.load(URLRequest(url: currentURL))
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, WebPreviewPolicy.allowedURL(from: url.absoluteString) != nil {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimation(nil)
        statusLabel.stringValue = "Loaded"
        if let title = webView.title, !title.isEmpty {
            window?.title = title
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimation(nil)
        statusLabel.stringValue = "Failed: \(error.localizedDescription)"
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimation(nil)
        statusLabel.stringValue = "Failed: \(error.localizedDescription)"
    }

    public func windowWillClose(_ notification: Notification) {
        webView.stopLoading()
    }

    @objc private func openInBrowser() {
        NSWorkspace.shared.open(currentURL)
    }

    @objc private func handleEditURL() {
        webView.stopLoading()
        close()
        onEditURL?()
    }
}
