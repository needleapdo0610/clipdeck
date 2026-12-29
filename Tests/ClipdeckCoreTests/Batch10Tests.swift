import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Batch 10: First-run setup and permission guidance (#7)")
struct OnboardingTests {
    @Test func showsOnlyOnCleanFirstLaunchAndAdaptsPermissionLabels() {
        #expect(OnboardingPolicy.shouldShowOnLaunch(hasCompletedOnboarding: false, hasExistingSettings: false))
        #expect(!OnboardingPolicy.shouldShowOnLaunch(hasCompletedOnboarding: true, hasExistingSettings: false))
        #expect(!OnboardingPolicy.shouldShowOnLaunch(hasCompletedOnboarding: false, hasExistingSettings: true))

        let v27 = PermissionStatus(accessibilityGranted: false, clipboardReadable: true, macOSMajorVersion: 27)
        #expect(v27.accessibilityPaneLabel.contains("System & App Protection"))

        let v15 = PermissionStatus(accessibilityGranted: false, clipboardReadable: true, macOSMajorVersion: 15)
        #expect(!v15.accessibilityPaneLabel.contains("System & App Protection"))
    }
}
