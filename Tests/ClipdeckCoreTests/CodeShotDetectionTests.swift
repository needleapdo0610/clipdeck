import Testing
@testable import ClipdeckCore

@Test func swiftDetectionAndScriptExtensions() {
    let sample = "func fetchUserProfile(userIdentifier: String, includePreferences: Bool, includeRecentActivity: Bool, timeout: TimeInterval) async throws -> UserProfile {"
    #expect(CodeLanguage.detect(sample) == .swift)
    #expect(CodeLanguage.typescript.filename(for: "const x: number = 1") == "snippet.ts")
    #expect(CodeLanguage.typescript.filename(for: "const x = <View />") == "snippet.tsx")
    #expect(CodeLanguage.javascript.filename(for: "const x = 1") == "snippet.js")
    #expect(CodeLanguage.javascript.filename(for: "const x = <View />") == "snippet.jsx")
}
