import Foundation
import VersaillesCore

/// Whose windows never appear in a picture of the screen.
///
/// Versailles leaves its own out, so that the model sees what the person sees. Password managers are always left out,
/// in front, behind or beside: checking which application is in front cannot tell what else is on the screen.
public enum CaptureExclusion {
    public static func leavesOut(
        processID: Int32, bundleIdentifier: String?, name: String?,
        ownProcessID: Int32, ownBundleIdentifier: String?, excludeOwnWindows: Bool
    ) -> Bool {
        if KnownApplications.isPasswordManager(bundleIdentifier, name: name) { return true }
        guard excludeOwnWindows else { return false }
        return processID == ownProcessID || (ownBundleIdentifier != nil && bundleIdentifier == ownBundleIdentifier)
    }
}
