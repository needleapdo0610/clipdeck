import Testing
@testable import ClipdeckCore

@Test func codeShotDetection() {
    #expect(CodeLanguage.detect("import Foundation\nfunc greet() { let name = \"hi\" }") == .swift)
    #expect(CodeLanguage.detect("interface User { name: string }") == .typescript)
    #expect(CodeLanguage.detect("def greet(self):\n    return 'hi'") == .python)
    #expect(CodeLanguage.detect("{\"name\": \"sample\", \"count\": 2}") == .json)
    #expect(CodeLanguage.detect("#!/bin/sh\necho hello") == .shell)
}
@Test func codeShotTokens() {
    let swift = CodeTokenizer.tokenize("let name = \"hello\" // note", language: .swift)
    #expect(swift.contains { $0.text == "let" && $0.kind == .keyword })
    #expect(swift.contains { $0.text == "\"hello\"" && $0.kind == .string })
    #expect(swift.contains { $0.kind == .comment })
    let json = CodeTokenizer.tokenize("{\"name\": 42}", language: .json)
    #expect(json.contains { $0.text == "\"name\"" && $0.kind == .property })
    #expect(json.contains { $0.text == "42" && $0.kind == .number })
    let python = CodeTokenizer.tokenize("def hello():\n    '''text\nmore''' # comment", language: .python)
    #expect(python.contains { $0.text == "hello" && $0.kind == .function })
    #expect(python.contains { $0.text.contains("more") && $0.kind == .string })
}
@Test func codeShotDimensionsAndOptions() throws {
    var options = CodeShotOptions(); options.backdrop = .transparent; options.padding = .none
    let base = try #require(CodeShotRenderer.render(code: "let x = 1", language: .swift, options: options))
    #expect(base.width % 2 == 0 && base.height % 2 == 0)
    options.padding = .m
    let padded = try #require(CodeShotRenderer.render(code: "let x = 1", language: .swift, options: options))
    #expect(padded.width - base.width == 256 && padded.height - base.height == 256)
    options.padding = .none; options.windowFrame = false
    let frameless = try #require(CodeShotRenderer.render(code: "let x = 1", language: .swift, options: options))
    #expect(base.height - frameless.height == 80)
    options.lineNumbers = true
    let numbered = try #require(CodeShotRenderer.render(code: "let x = 1", language: .swift, options: options))
    #expect(AnnotationRenderer.encodePNG(frameless) != AnnotationRenderer.encodePNG(numbered))
}

@Test func codeShotLayoutAndDetection() throws {
    let tsx = "import React from 'react'\nconst Code = () => { return (<div>Beautiful code snippets</div>) }\nexport default Code"
    #expect([CodeLanguage.javascript, .typescript].contains(CodeLanguage.detect(tsx)))
    #expect(CodeLanguage.detect("<!DOCTYPE html><html><body>Hello</body></html>") == .html)
    #expect(CodeLanguage.detect("這是一段中文文字。它描述了一個簡單的例子。") == .plain)
    #expect(CodeLanguage.detect("This is a simple sentence, with punctuation.") == .plain)
    #expect(CodeLanguage.python.defaultFilename == "snippet.py")
    let tokens = CodeTokenizer.tokenize("def fibonacci(limit: int) -> list[int]:", language: .python)
    #expect(tokens.filter { ["int", "list"].contains($0.text) }.allSatisfy { $0.kind == .type })
    #expect(CodeShotLayout.tidy("\n\t  one  \r\n\t    two\t\n\n\n\n\t  three \n") == ["one", "  two", "", "", "three"])
    #expect(CodeShotLayout.tidy("a\tb") == ["a   b"])
    let rows = CodeShotLayout.rows("    " + String(repeating: "word ", count: 50), language: .swift)
    #expect(rows.count > 1)
    #expect(rows.allSatisfy { $0.text.count <= 100 })
    #expect(rows.dropFirst().allSatisfy { $0.text.hasPrefix("    ") && $0.lineNumber == nil })
    let prose = CodeShotLayout.rows(String(repeating: "中文文字", count: 9) + "。接下來的文字。", language: .plain)
    #expect(prose.count > 1)
    #expect(prose.allSatisfy { !$0.text.hasPrefix("。") })
    var options = CodeShotOptions(); options.padding = .none; options.backdrop = .transparent
    let image = try #require(CodeShotRenderer.render(code: String(repeating: "中文字", count: 20), language: .plain, options: options))
    #expect(image.width > 500 && image.width < 1600)
}
