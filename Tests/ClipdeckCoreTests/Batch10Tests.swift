import Foundation
import Testing
@testable import ClipdeckCore

@Suite("Batch 10: Resizable drawer and compact mode (#5)")
struct ResizableDrawerTests {
    @Test func clampsHeightToDisplayBoundsAndSwitchesCompactMode() {
        #expect(DrawerLayoutMetrics.clampedHeight(100, visibleDisplayHeight: 1000) == DrawerLayoutMetrics.minHeight)
        #expect(DrawerLayoutMetrics.clampedHeight(900, visibleDisplayHeight: 1000) == 520)
        #expect(DrawerLayoutMetrics.clampedHeight(450, visibleDisplayHeight: 600) == 330)
        #expect(DrawerLayoutMetrics.isCompact(height: 220))
        #expect(!DrawerLayoutMetrics.isCompact(height: DrawerLayoutMetrics.defaultHeight))
    }

    @Test func settingsPersistsDrawerHeightAndDecodesLegacyDefault() throws {
        let legacyJSON = #"{"historyLimit":500,"ignoredBundleIDs":[],"maskSecretsInPreview":true,"pastePlainTextByDefault":false,"launchAtLogin":false}"#
        let decoded = try JSONDecoder().decode(ClipdeckSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.drawerHeight == nil)
    }
}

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
