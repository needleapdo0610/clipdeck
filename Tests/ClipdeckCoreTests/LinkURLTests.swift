import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Link URL validation")
struct LinkURLTests {
    @Test("Accepts http and https URLs with a host")
    func acceptsWebURLs() {
        #expect(LinkURL.validated("https://example.com/path?q=1")?.host == "example.com")
        #expect(LinkURL.validated("http://example.com")?.scheme == "http")
        #expect(LinkURL.validated("  HTTPS://example.com/a  ") != nil)
    }

    @Test("Rejects non-web schemes and non-URLs")
    func rejectsOtherSchemes() {
        for text in ["javascript:alert(1)", "file:///etc/hosts", "ftp://example.com", "mailto:a@example.com", "example.com", "https://", "not a url", ""] {
            #expect(LinkURL.validated(text) == nil, "should reject \(text)")
        }
    }

    @Test("Only link clips expose an openable URL")
    func onlyLinks() {
        let link = ClipItem(kind: .link, contentHash: "a", textContent: "https://example.com", title: "example.com")
        let text = ClipItem(kind: .text, contentHash: "b", textContent: "https://example.com", title: "")
        let bad = ClipItem(kind: .link, contentHash: "c", textContent: "javascript:alert(1)", title: "")
        #expect(link.openableURL != nil)
        #expect(text.openableURL == nil)
        #expect(bad.openableURL == nil)
    }
}
