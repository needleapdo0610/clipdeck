import Foundation

// MARK: - #7 First-Run Setup & Permission Guidance

public struct PermissionStatus: Equatable, Sendable {
    public let accessibilityGranted: Bool
    public let clipboardReadable: Bool
    public let macOSMajorVersion: Int

    public init(accessibilityGranted: Bool, clipboardReadable: Bool, macOSMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        self.accessibilityGranted = accessibilityGranted
        self.clipboardReadable = clipboardReadable
        self.macOSMajorVersion = macOSMajorVersion
    }

    /// Adapts Accessibility System Settings label for newer macOS versions (e.g., macOS 27+).
    public var accessibilityPaneLabel: String {
        if macOSMajorVersion >= 27 {
            return "System Settings → Privacy & Security → Accessibility (System & App Protection)"
        }
        return "System Settings → Privacy & Security → Accessibility"
    }

    public var accessibilitySettingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }
}

public enum OnboardingPolicy {
    public static let completedKey = "io.clipdeck.onboarding.completed.v1"

    /// Shows setup only on a clean first launch; existing users who already saved settings skip it automatically.
    public static func shouldShowOnLaunch(hasCompletedOnboarding: Bool, hasExistingSettings: Bool) -> Bool {
        !hasCompletedOnboarding && !hasExistingSettings
    }
}
