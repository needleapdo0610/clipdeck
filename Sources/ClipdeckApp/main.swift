import AppKit
import ClipdeckCore

// Debug entry points. They never post keystrokes and exit when done.
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--translate-benchmark") {
    let path = i + 1 < arguments.count ? arguments[i + 1] : ""
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    _ = NSApplication.shared
    Task { @MainActor in
        await SelectionTranslator.runDebugBenchmark(text: text)
        exit(0)
    }
    app_run()
} else if let i = arguments.firstIndex(of: "--render-translation-card") {
    let dir = i + 1 < arguments.count ? arguments[i + 1] : "."
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let sample = (i + 2 < arguments.count ? try? String(contentsOfFile: arguments[i + 2], encoding: .utf8) : nil) ?? "Sample"
        let translated = (i + 3 < arguments.count ? try? String(contentsOfFile: arguments[i + 3], encoding: .utf8) : nil) ?? sample
        for (name, dark) in [("dark", true), ("light", false)] {
            let hud = TranslationHUD()
            let content = TranslationHUD.CardContent(original: sample, translated: translated, source: "zh-Hant", target: "en", note: nil, canReplace: true, canSwap: true)
            if let rep = hud.renderCardForReview(content, dark: dark), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("translation-card-\(name).png"))
            }
        }
        exit(0)
    }
}

if let i = arguments.firstIndex(of: "--render-settings") {
    let dir = i + 1 < arguments.count ? arguments[i + 1] : "."
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        for (name, dark) in [("dark", true), ("light", false)] {
            let controller = SettingsWindowController(settings: ClipdeckSettings.load(), onSettingsChanged: { _ in })
            if let rep = controller.renderForReview(dark: dark, showProvider: true), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-translation-\(name).png"))
            }
        }
        exit(0)
    }
}

func app_run() { NSApplication.shared.run() }

if !arguments.contains("--translate-benchmark") && !arguments.contains("--render-settings") {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
