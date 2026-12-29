import Foundation
import Testing
@testable import ClipdeckCore

private func makeClip(_ text: String, kind: ClipKind = .text) -> ClipItem {
    ClipItem(
        kind: kind,
        contentHash: ClipDraft.contentHash(forText: text + UUID().uuidString),
        textContent: text,
        title: text,
        byteSize: text.utf8.count
    )
}

@Suite("Batch 6: Basic sequential paste queue (#28)")
struct BasicPasteQueueTests {
    @Test func collectsOnlyWhileActiveAndDequeuesInFIFOOrder() {
        let q = PasteQueue()
        #expect(!q.isActive)
        #expect(!q.shouldInterceptPaste)
        #expect(q.enqueueCaptured(makeClip("ignored before start")) == nil)

        q.start()
        #expect(q.isActive)
        #expect(!q.shouldInterceptPaste)

        let a = q.enqueueCaptured(makeClip("first"))
        let b = q.enqueueCaptured(makeClip("second"))
        let c = q.enqueueCaptured(makeClip("third"))
        #expect(a != nil && b != nil && c != nil)
        #expect(q.shouldInterceptPaste)
        #expect(q.items.map(\.clip.textContent) == ["first", "second", "third"])

        #expect(q.dequeueNext()?.clip.textContent == "first")
        #expect(q.dequeueNext()?.clip.textContent == "second")
        #expect(q.dequeueNext()?.clip.textContent == "third")
        #expect(q.dequeueNext() == nil)
        #expect(!q.shouldInterceptPaste)
    }

    @Test func respectsPrivacyFilterAndRestoresOnStopOrTapFailure() {
        let q = PasteQueue()
        q.start()
        #expect(q.enqueueCaptured(makeClip("secret"), privacyAllowed: false) == nil)
        #expect(q.items.isEmpty)

        _ = q.enqueueCaptured(makeClip("safe"))
        q.setInterceptionState(.permissionDenied)
        #expect(q.interceptionState == .permissionDenied)
        q.setInterceptionState(.tapDisabled)
        #expect(q.interceptionState == .tapDisabled)

        q.stop()
        #expect(!q.isActive)
        #expect(q.items.isEmpty)
        #expect(!q.shouldInterceptPaste)
        #expect(q.interceptionState == .inactive)
    }

    @Test func settingsDecodesLegacyPayloadWithoutPasteQueueShortcut() throws {
        let legacyJSON = #"{"historyLimit":500,"ignoredBundleIDs":[],"maskSecretsInPreview":true,"pastePlainTextByDefault":false,"launchAtLogin":false}"#
        let decoded = try JSONDecoder().decode(ClipdeckSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.pasteQueueShortcut == ClipdeckSettings.defaultPasteQueueShortcut)
    }
}

@Suite("Batch 6: Advanced sequential queue controls (#29)")
struct AdvancedPasteQueueTests {
    @Test func enqueueFromDrawerReorderReverseRemoveAndUndo() {
        let q = PasteQueue()
        let added = q.enqueueFromDrawer([makeClip("one"), makeClip("two"), makeClip("three")])
        #expect(q.isActive)
        #expect(added.count == 3)
        #expect(q.items.map(\.clip.textContent) == ["one", "two", "three"])

        #expect(q.move(fromIndex: 0, toIndex: 2))
        #expect(q.items.map(\.clip.textContent) == ["two", "three", "one"])

        q.reverse()
        #expect(q.items.map(\.clip.textContent) == ["one", "three", "two"])

        let midID = q.items[1].id
        #expect(q.dequeue(entryID: midID)?.clip.textContent == "three")
        #expect(q.items.map(\.clip.textContent) == ["one", "two"])

        #expect(q.undo())
        #expect(q.items.map(\.clip.textContent) == ["one", "three", "two"])
        #expect(q.undo())
        #expect(q.items.map(\.clip.textContent) == ["two", "three", "one"])
        #expect(q.undo())
        #expect(q.items.map(\.clip.textContent) == ["one", "two", "three"])
    }

    @Test func pasteAllAndPlainTextToggle() {
        let q = PasteQueue()
        q.enqueueFromDrawer([makeClip("alpha"), makeClip("beta")])
        q.plainTextMode = true
        let plan = q.pasteAllPlan()
        if case .joinedText(let text, let notice) = plan {
            #expect(text == "alpha\nbeta")
            #expect(notice == nil)
        } else {
            Issue.record("Expected joinedText plan")
        }
        q.markAllPasted()
        #expect(q.items.isEmpty)
        #expect(!q.shouldInterceptPaste)
        #expect(q.undo())
        #expect(q.items.count == 2)
    }
}
