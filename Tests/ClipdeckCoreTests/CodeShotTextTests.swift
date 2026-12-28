import Foundation
import Testing
@testable import ClipdeckCore

private let chatSample = """
Readers 應該還是比較習慣 local units, 但如果只用 Currency Symbol
EU 的 orders 會看不出來是 NZD / AUD / USD

剛剛討論過, 所以在 Total 那邊是不是直接顯示 Currency ISO Code + Currency Symbol 會比較好?

Example:
USD$ 471,123.55
NZD$ 500,000.00
JPY¥ 160,000,000
"""

private let standupSample = """
[Yesterday / 昨天完成事項] (12/24)
- NOTE-15609 [Book Club] Enhancement list 評估、開票並完成實作
  - 開票 NOTE-16974~16981，共 8 張
  - 新增 Dashboard tab、Approve / Export 權限名單
  - PR docs#1483、#1486 已 merge 並部署到 staging
- NOTE-16972 [Guides] 修復 目錄頁的搜尋選單無法使用
  - PR docs#4791 已 merge
- [Library] 推進 PR books#33 的 review 與 merge

[Today / 今日預定事項] (12/28)
- NOTE-15609 [Book Club] 確認 staging 的設定
- NOTE-16913 跟 owner 確認環境設定
"""

@Test func codeShotDetectsCode() {
    let samples: [(String, [CodeLanguage])] = [
        ("import Foundation\nfunc greet() { let name = \"hi\" }", [.swift]),
        ("func fetchUserProfile(userIdentifier: String, includePreferences: Bool, includeRecentActivity: Bool, timeout: TimeInterval) async throws -> UserProfile {", [.swift]),
        ("struct Point {\n    var x: Double\n    var y: Double\n}", [.swift]),
        ("guard let self else { return }", [.swift]),
        ("interface User { name: string }", [.typescript]),
        ("const x: number = 1", [.typescript]),
        ("type ID = string | number", [.typescript]),
        ("import React from 'react'\nconst Code = () => { return (<div>Beautiful code snippets</div>) }\nexport default Code", [.javascript, .typescript]),
        ("const App = () => <View title=\"hi\" />", [.javascript, .typescript]),
        ("function add(a, b) {\n  return a + b;\n}", [.javascript]),
        ("const f = (x) => x * 2", [.javascript]),
        ("console.log('hello')", [.javascript]),
        ("def greet(self):\n    return 'hi'", [.python]),
        ("import os\nfor f in os.listdir('.'):\n    print(f)", [.python]),
        ("fn main() {\n    let mut x = 1;\n}", [.rust]),
        ("use std::collections::HashMap;", [.rust]),
        ("package main\n\nfunc main() {\n    x := 1\n}", [.go]),
        ("{\"name\": \"sample\", \"count\": 2}", [.json]),
        ("#!/bin/sh\necho hello", [.shell]),
        ("$ ls -la\n$ cd src", [.shell]),
        ("SELECT id, name FROM users WHERE id = 1;", [.sql]),
        ("<!DOCTYPE html><html><body>Hello</body></html>", [.html]),
        ("<div class=\"a\">\n  <p>Hi</p>\n</div>", [.html]),
        (".card {\n  color: red;\n  margin: 0;\n}", [.css]),
        ("struct Point { x: i32 }\nimpl Point {\n    fn new(x: i32) -> Self { let p = Point { x }; p }\n}", [.rust]),
        ("self.name = name\nself.age = age", [.python]),
    ]
    for (code, expected) in samples {
        let detected = CodeLanguage.detect(code)
        #expect(expected.contains(detected), "\(code) detected as \(detected)")
    }
}

@Test func codeShotDetectsProseAsPlainText() {
    let samples = [
        chatSample,
        "Note: Please review the draft before Friday. Example: USD amounts are listed below.",
        "Meeting notes\nAttendees: Alice, Bob\nAction: send the report",
        "價格: NT$ 1,200\n數量: 3",
        "Hi team, the export is ready. Please check it.",
        "Reminder: standup at 10:30\nRoom: 5F",
        "這是一段中文文字。它描述了一個簡單的例子。",
        "This is a simple sentence, with punctuation.",
    ]
    for text in samples {
        let detected = CodeLanguage.detect(text)
        #expect(detected == .plain, "\(text) detected as \(detected)")
    }
    #expect(CodeLanguage.plain.title == "Plain text")
    #expect(CodeLanguage.notes.title == "Notes")
}

@Test func codeShotPlainTextKeepsHardLineBreaks() {
    let rows = CodeShotLayout.rows(chatSample, language: .plain)
    let texts = rows.map(\.text)
    #expect(texts.contains("Example:"))
    for amount in ["USD$ 471,123.55", "NZD$ 500,000.00", "JPY¥ 160,000,000"] { #expect(texts.contains(amount)) }
    #expect(texts.first?.hasPrefix("Readers") == true && texts.first?.hasSuffix("Currency Symbol") == true)
    #expect(texts.count > 1 && texts[1].hasPrefix("EU"))
    #expect(rows.filter { $0.text.isEmpty }.count == 2)
    #expect(rows.compactMap(\.lineNumber) == Array(1...9))
    #expect(CodeShotLayout.tidy("a\u{2028}b\u{2029}c\u{0085}d") == ["a", "b", "c", "d"])
}

@Test func codeShotPlainTextSoftWrapsOnlyLongLines() {
    let long = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces)
    let rows = CodeShotLayout.rows("short\n" + long, language: .plain)
    #expect(rows.count > 2)
    #expect(rows[0].text == "short" && rows[0].lineNumber == 1)
    #expect(rows[1].lineNumber == 2)
    #expect(rows.dropFirst(2).allSatisfy { $0.lineNumber == nil && !$0.text.hasPrefix(" ") })
}

@Test func codeShotDetectsAndParsesNotes() {
    #expect(CodeLanguage.detect(standupSample) == .notes)
    #expect(CodeLanguage.detect("- buy milk\n- call the office") == .notes)
    #expect(CodeLanguage.detect("- Old wording of the policy\n+ New wording of the policy") != .notes)
    #expect(CodeLanguage.detect("# install deps\nnpm install\n# start the server\nnpm start") != .notes)
    let blocks = CodeShotNotes.parse(standupSample)
    #expect(blocks.first == .heading(title: "Yesterday / 昨天完成事項", date: "12/24"))
    #expect(blocks.contains(.heading(title: "Today / 今日預定事項", date: "12/28")))
    let bullets = blocks.compactMap { block -> (Int, String)? in
        if case .bullet(let level, let marker, _) = block { return (level, marker) } else { return nil }
    }
    #expect(bullets.map(\.0) == [1, 2, 2, 2, 1, 2, 1, 1, 1])
    #expect(bullets.allSatisfy { $0.1 == ($0.0 == 1 ? "•" : "◦") })
    guard case .bullet(_, _, let first) = blocks[1] else { Issue.record("expected a bullet"); return }
    #expect(first == [CodeShotNoteRun(.reference, "NOTE-15609"), CodeShotNoteRun(.text, " "), CodeShotNoteRun(.tag, "Book Club"), CodeShotNoteRun(.text, " Enhancement list 評估、開票並完成實作")])
    #expect(CodeShotNotes.runs("開票 NOTE-16974~16981，共 8 張").contains(CodeShotNoteRun(.reference, "NOTE-16974~16981")))
    let pullRequests = CodeShotNotes.runs("PR docs#1483、#1486 已 merge").filter { $0.kind == .reference }.map(\.text)
    #expect(pullRequests == ["docs#1483、#1486"])
    let ordered = CodeShotNotes.parse("Intro line\n1. first\n2. second")
    #expect(ordered.first == .paragraph(runs: [CodeShotNoteRun(.text, "Intro line")]))
    #expect(ordered.last == .bullet(level: 1, marker: "2.", runs: [CodeShotNoteRun(.text, "second")]))
    #expect(CodeShotNotes.parse("# Plan\n**Risks**").allSatisfy { if case .heading = $0 { return true } else { return false } })
}

@Test func codeShotRendersNotesOnEveryTheme() throws {
    var options = CodeShotOptions(); options.padding = .none; options.backdrop = .transparent; options.lineNumbers = true
    for theme in CodeTheme.allCases {
        let image = try #require(CodeShotRenderer.render(code: standupSample, theme: theme, options: options))
        #expect(image.width <= 1440 && image.width >= 720)
    }
    options.windowFrame = false
    let frameless = try #require(CodeShotRenderer.render(code: standupSample, options: options))
    options.windowFrame = true
    let framed = try #require(CodeShotRenderer.render(code: standupSample, options: options))
    #expect(framed.height - frameless.height == 80)
}

@Test func codeShotPreferencesRoundTrip() throws {
    let suite = "CodeShotPreferencesTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(CodeShotPreferences.load(from: defaults) == .defaults)
    let custom = CodeShotPreferences(theme: .paper, backdrop: .ocean, padding: .l, lineNumbers: true, windowFrame: false)
    custom.save(to: defaults)
    #expect(CodeShotPreferences.load(from: defaults) == custom)
    defaults.set("bogus", forKey: "codeShot.theme"); defaults.set("auto", forKey: "codeShot.backdrop")
    let fallback = CodeShotPreferences.load(from: defaults)
    #expect(fallback.theme == CodeShotPreferences.defaults.theme && fallback.backdrop == CodeShotPreferences.defaults.backdrop)
    #expect(fallback.padding == .l)
}

@Test func codeShotSpacingSkipsCJKPunctuation() {
    let thin = "\u{2009}"
    // Letters and digits on both sides still get the thin space.
    #expect(CodeShotLayout.spaced("新增Dashboard") == "新增" + thin + "Dashboard")
    #expect(CodeShotLayout.spaced("Dashboard四張") == "Dashboard" + thin + "四張")
    #expect(CodeShotLayout.spaced("2026年") == "2026" + thin + "年")
    // Nothing is inserted next to full-width or CJK punctuation.
    for mark in ["、", "。", "，", "．", "；", "：", "！", "？", "「", "」", "『", "』", "（", "）", "【", "】", "〈", "〉", "《", "》", "～", "・"] {
        #expect(CodeShotLayout.spaced("tab" + mark + "Approve") == "tab" + mark + "Approve", "\(mark)")
        #expect(CodeShotLayout.spaced("權限" + mark + "Export") == "權限" + mark + "Export", "\(mark)")
        #expect(CodeShotLayout.spaced("Export" + mark + "權限") == "Export" + mark + "權限", "\(mark)")
        #expect(CodeShotLayout.spaced("中文" + mark + "English") == "中文" + mark + "English", "\(mark)")
    }
    // Spaces that are in the source stay as they are.
    #expect(CodeShotLayout.spaced("Dashboard、 Overview") == "Dashboard、 Overview")
    #expect(CodeShotLayout.spaced("新增 Dashboard tab、Approve / Export 權限名單、Export all") == "新增 Dashboard tab、Approve / Export 權限名單、Export all")
}

@Test func codeShotHighlightsChainedReferences() {
    func references(_ text: String) -> [String] { CodeShotNotes.runs(text).filter { $0.kind == .reference }.map(\.text) }
    #expect(references("訂閱 NOTE-16975~16980~16981 已 Done") == ["NOTE-16975~16980~16981"])
    #expect(references("訂閱 NOTE-16975～16980～16981 已 Done") == ["NOTE-16975～16980～16981"])
    #expect(references("開票 NOTE-16974~16981，共 8 張") == ["NOTE-16974~16981"])
    #expect(references("NOTE-16975、16980、16981") == ["NOTE-16975、16980、16981"])
    #expect(references("NOTE-16975、#16980") == ["NOTE-16975、#16980"])
    #expect(references("PR docs#1483、#1486 已 merge") == ["docs#1483、#1486"])
    #expect(references("PR docs#1483、 #1486") == ["docs#1483、 #1486"])
    #expect(references("PR docs#1483, #1486 and #1490") == ["docs#1483, #1486", "#1490"])
    #expect(references("#1483, #1486") == ["#1483, #1486"])
    // A comma followed by a plain number is not a reference list.
    #expect(references("NOTE-16975, 3 items") == ["NOTE-16975"])
    #expect(references("NOTE-16975~") == ["NOTE-16975"])
}
