import Foundation
import Testing
@testable import ClipdeckCore

@Test func normalizeOCRText() {
    #expect(OCRTextFormatter.normalize(["  First ", "", " \n  ", " Second\nThird "]) == "First\n\nSecond\nThird")
    #expect(OCRTextFormatter.normalize([" ", "\n"]) == nil)
}

@Test func screenshotSettingsMigrationAndFilename() throws {
    let old = #"{"historyLimit":123,"ignoredBundleIDs":["example.app"],"maskSecretsInPreview":false,"pastePlainTextByDefault":true,"launchAtLogin":true}"#.data(using: .utf8)!
    let settings = try JSONDecoder().decode(ClipdeckSettings.self, from: old)
    #expect(settings.historyLimit == 123 && settings.ignoredBundleIDs == ["example.app"] && settings.launchAtLogin)
    #expect(settings.screenshot == ScreenshotSettings())
    #expect(try JSONDecoder().decode(ClipdeckSettings.self, from: JSONEncoder().encode(settings)) == settings)
    let date = Date(timeIntervalSince1970: 0)
    #expect(FilenameTemplateFormatter.format(template: "%Y/%y-%m-%d %H:%I %M:%S %p %a %A", date: date, timeZone: TimeZone(secondsFromGMT: 0)!) == "1970-70-01-01 00-12 00-00 AM Thu Thursday.png")
}
