import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Batch 8: Timed pause (#41)")
struct TimedPauseTests {
    @Test func pausesForDurationAutoResumesAfterWakeAndSupportsManualResume() {
        let controller = TimedPauseController()
        var events: [Bool] = []
        controller.onStateChanged = { events.append($0) }

        let t0 = Date(timeIntervalSince1970: 1_000_000)
        controller.pause(for: .minutes5, now: t0)
        #expect(controller.checkExpiration(now: t0.addingTimeInterval(120)))
        #expect(controller.remainingTime(at: t0.addingTimeInterval(120)) == 180)

        // Simulate sleep/wake jumping past the 5-minute deadline
        #expect(!controller.checkExpiration(now: t0.addingTimeInterval(360)))
        #expect(!controller.isPausedState)
        #expect(events == [true, false])

        // Indefinite pause stays paused until manual resume
        controller.pause(for: .indefinite, now: t0)
        #expect(controller.checkExpiration(now: t0.addingTimeInterval(86_400)))
        #expect(controller.remainingTime(at: t0) == nil)
        controller.resume()
        #expect(!controller.isPausedState)
    }
}

@Suite("Batch 8: Confidential, transient, app exclusions, and screen sharing (#42, #43, #44)")
struct PrivacyControlsTests {
    @Test func separateConfidentialAndTransientTogglesWorkIndependently() {
        let concealed = ["org.nspasteboard.ConcealedType"]
        let transient = ["org.nspasteboard.TransientType"]

        #expect(PrivacyFilter.shouldIgnore(pasteboardTypes: concealed, sourceBundleID: nil, ignoreConfidential: true, ignoreTransient: false))
        #expect(!PrivacyFilter.shouldIgnore(pasteboardTypes: concealed, sourceBundleID: nil, ignoreConfidential: false, ignoreTransient: true))

        #expect(PrivacyFilter.shouldIgnore(pasteboardTypes: transient, sourceBundleID: nil, ignoreConfidential: false, ignoreTransient: true))
        #expect(!PrivacyFilter.shouldIgnore(pasteboardTypes: transient, sourceBundleID: nil, ignoreConfidential: true, ignoreTransient: false))

        #expect(!PrivacyFilter.shouldIgnore(pasteboardTypes: concealed + transient, sourceBundleID: nil, ignoreConfidential: false, ignoreTransient: false))
    }

    @Test func defaultExclusionsIncludeApplePasswordsAndValidatorFlagsInvalidEntries() {
        #expect(PrivacyFilter.defaultIgnoredBundleIDs.contains("com.apple.Passwords"))
        #expect(PrivacyFilter.shouldIgnore(pasteboardTypes: [], sourceBundleID: "com.apple.Passwords"))

        let parsed = BundleIDValidator.parse("com.apple.Passwords\nnot a bundle id\ncom.1password.1password\n.leading.dot\n")
        #expect(parsed.valid == ["com.apple.Passwords", "com.1password.1password"])
        #expect(parsed.invalid == ["not a bundle id", ".leading.dot"])
    }

    @Test func settingsMigrationPreservesPrivacyDefaults() throws {
        let legacyJSON = #"{"historyLimit":500,"ignoredBundleIDs":["com.apple.Passwords"],"maskSecretsInPreview":true,"pastePlainTextByDefault":false,"launchAtLogin":false}"#
        let decoded = try JSONDecoder().decode(ClipdeckSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.ignoreConfidentialContent == true)
        #expect(decoded.ignoreTransientContent == true)
        #expect(decoded.hideDuringScreenSharing == false)
    }
}
