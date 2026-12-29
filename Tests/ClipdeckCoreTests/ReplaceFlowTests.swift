import Testing
@testable import ClipdeckCore

@Suite struct ReplaceFlowTests {
    let original = "The weather is nice today."
    let translation = "今天天氣很好。"

    @Test func axWriteThatChangesValueIsReplaced() {
        let o = ReplaceFlow.observe(originalSelection: original, translation: translation,
                                    valueBefore: "Hello. The weather is nice today.", valueAfter: "Hello. 今天天氣很好。", selectionAfter: "")
        #expect(o == .replaced)
        #expect(ReplaceFlow.afterAXWrite(attempted: true, observation: o) == .done)
    }

    @Test func axWriteReportingSuccessWithoutChangeFallsBackToPaste() {
        let o = ReplaceFlow.observe(originalSelection: original, translation: translation,
                                    valueBefore: "Hello. The weather is nice today.", valueAfter: "Hello. The weather is nice today.", selectionAfter: original)
        #expect(o == .unchanged)
        #expect(ReplaceFlow.afterAXWrite(attempted: true, observation: o) == .paste)
    }

    @Test func unverifiableAXWriteFallsBackToPaste() {
        let o = ReplaceFlow.observe(originalSelection: original, translation: translation,
                                    valueBefore: nil, valueAfter: nil, selectionAfter: "")
        #expect(o == .unknown)
        #expect(ReplaceFlow.afterAXWrite(attempted: true, observation: o) == .paste)
        #expect(ReplaceFlow.afterAXWrite(attempted: false, observation: .replaced) == .paste)
    }

    @Test func selectionStillShowingTranslationCountsAsReplaced() {
        let o = ReplaceFlow.observe(originalSelection: original, translation: translation,
                                    valueBefore: nil, valueAfter: nil, selectionAfter: translation)
        #expect(o == .replaced)
    }

    @Test func changedSelectionIsLostUnlessRestored() {
        #expect(ReplaceFlow.selectionState(original: original, current: "Good morning", restored: nil) == .selectionLost)
        #expect(ReplaceFlow.selectionState(original: original, current: "Good morning", restored: original) == nil)
        #expect(ReplaceFlow.selectionState(original: original, current: "", restored: nil) == nil)
        #expect(ReplaceFlow.selectionState(original: original, current: original, restored: nil) == nil)
    }

    @Test func pasteFailuresAreReported() {
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: false, posted: true, observation: .unknown) == .fail(.sourceNotFrontmost))
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: true, posted: false, observation: .unknown) == .fail(.eventNotPosted))
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: true, posted: true, observation: .unchanged) == .fail(.pasteUnchanged))
    }

    @Test func pasteThatChangedOrCannotBeCheckedIsDone() {
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: true, posted: true, observation: .replaced) == .done)
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: true, posted: true, observation: .unknown) == .done)
    }

    @Test func pasteUnchangedWhenValueAndSelectionStay() {
        let o = ReplaceFlow.observe(originalSelection: original, translation: translation,
                                    valueBefore: "abc", valueAfter: "abc", selectionAfter: original)
        #expect(ReplaceFlow.afterPaste(sourceFrontmost: true, posted: true, observation: o) == .fail(.pasteUnchanged))
    }

    @Test func everyFailureMessageSaysTheTranslationIsCopied() {
        for f in [ReplaceFailure.accessibilityDenied, .selectionLost, .sourceNotFrontmost, .eventNotPosted, .pasteUnchanged] {
            #expect(f.message.contains("clipboard"))
        }
    }
}
