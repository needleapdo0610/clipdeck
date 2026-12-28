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
            let originalLines = TranslationLayout.split(sample)
            let translatedLines = TranslationLayout.split(translated)
            var content = TranslationHUD.CardContent(original: sample, translated: translated, source: "zh-Hant", target: "en", note: nil, canReplace: true, canSwap: true)
            content.originalLines = originalLines
            content.translatedLines = translatedLines
            content.translatedBodies = translatedLines.map(\.body)
            if let rep = hud.renderCardForReview(content, dark: dark), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("translation-card-\(name).png"))
            }
            var readOnly = content
            readOnly.canReplace = false
            if let rep = hud.renderCardForReview(readOnly, dark: dark), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("translation-card-readonly-\(name).png"))
            }
            // Streaming snapshot: the first 8 translatable lines are done, the rest are muted originals.
            var streaming = content
            var bodies = originalLines.map(\.body)
            var pending = [Bool](repeating: false, count: originalLines.count)
            var done = 0
            let total = originalLines.filter { $0.translatable && !$0.body.trimmingCharacters(in: .whitespaces).isEmpty }.count
            for (i, line) in originalLines.enumerated() {
                guard line.translatable, !line.body.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                if done < 8, i < translatedLines.count { bodies[i] = translatedLines[i].body; done += 1 } else { pending[i] = true }
            }
            streaming.translatedLines = originalLines
            streaming.translatedBodies = bodies
            streaming.pending = pending
            streaming.progress = "\(done)/\(total)"
            streaming.canReplace = false
            streaming.canSwap = false
            if let rep = hud.renderCardForReview(streaming, dark: dark), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("translation-card-streaming-\(name).png"))
            }
        }
        exit(0)
    }
}

if let i = arguments.firstIndex(of: "--render-settings") {
    let dir = i + 1 < arguments.count ? arguments[i + 1] : "."
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let sizes: [(String, NSSize)] = [("default", NSSize(width: 540, height: 760)), ("min", NSSize(width: 520, height: 420))]
        for (name, dark) in [("dark", true), ("light", false)] {
            for (sizeName, size) in sizes {
                for bottom in [false, true] {
                    let suffix = sizeName + (bottom ? "-bottom" : "-top")
                    let controller = SettingsWindowController(settings: ClipdeckSettings.load(), onSettingsChanged: { _ in })
                    if let rep = controller.renderForReview(dark: dark, showProvider: true, size: size, bottom: bottom), let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-provider-\(name)-\(suffix).png"))
                    }
                    let onDevice = SettingsWindowController(settings: ClipdeckSettings.load(), onSettingsChanged: { _ in })
                    if let rep = onDevice.renderForReview(dark: dark, showProvider: false, size: size, bottom: bottom), let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-ondevice-\(name)-\(suffix).png"))
                    }
                }
            }
            let full = SettingsWindowController(settings: ClipdeckSettings.load(), onSettingsChanged: { _ in })
            if let rep = full.renderForReview(dark: dark, showProvider: true, size: NSSize(width: 540, height: 760), fullHeight: true), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-provider-\(name)-full.png"))
            }
            let fullOn = SettingsWindowController(settings: ClipdeckSettings.load(), onSettingsChanged: { _ in })
            if let rep = fullOn.renderForReview(dark: dark, showProvider: false, size: NSSize(width: 540, height: 760), fullHeight: true), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-ondevice-\(name)-full.png"))
            }
        }
        exit(0)
    }
}

func app_run() { NSApplication.shared.run() }

if let i = arguments.firstIndex(of: "--render-translation-progress") {
    let dir = i + 1 < arguments.count ? arguments[i + 1] : "."
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        for (name, dark) in [("dark", true), ("light", false)] {
            let hud = TranslationHUD()
            if let rep = hud.renderProgressForReview("Translating\u{2026} 8/18", dark: dark), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("translation-progress-\(name).png"))
            }
        }
        exit(0)
    }
}

if !arguments.contains("--translate-benchmark") && !arguments.contains("--render-settings") && !arguments.contains("--render-translation-progress") {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
