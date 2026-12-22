import Foundation

/// Which application bundles the person can mean when they say a name: the ones they open and see.
///
/// The catalog feeds the spoken name vocabulary and the "which one?" question when two apps answer to the same
/// name, so a background helper in it ("SystemUIServer", "SystemIntents") turns "abre o System" into a question
/// about processes. The rules are pure so they can be tested without a Mac; the Mac scanner reads the property
/// list and applies them.
public enum InstalledAppEligibility: Sendable {
    /// Whether an `Info.plist` flag (`LSUIElement`, `LSBackgroundOnly`) is on.
    ///
    /// Property lists in the wild write these flags as a boolean, a number, or a string ("1", "YES", "true"):
    /// system helpers such as SystemUIServer use `<string>1</string>`. Reading only a boolean let those through.
    /// An absent or unreadable value is off.
    public static func isOn(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.boolValue
        case let text as String:
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes", "y": return true
            default: return false
            }
        default:
            return false
        }
    }

    /// Whether the bundle declares an icon. An app the person opens has one; a helper that only hosts
    /// services does not (it has no Dock presence for the icon to appear in), and it has no name worth speaking.
    public static func declaresIcon(_ infoPlist: [String: Any]) -> Bool {
        for key in ["CFBundleIconFile", "CFBundleIconName"] {
            if let name = infoPlist[key] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        if let files = infoPlist["CFBundleIconFiles"] as? [String], files.contains(where: { !$0.isEmpty }) { return true }
        if let icons = infoPlist["CFBundleIcons"] as? [String: Any], !icons.isEmpty { return true }
        return false
    }

    /// Whether `CFBundlePackageType` is one of an application: "APPL", or "FNDR", which the system's file manager
    /// declares instead. An absent type says nothing against an `.app` bundle.
    public static func isApplicationPackageType(_ type: Any?) -> Bool {
        guard let type = type as? String else { return true }
        return type == "APPL" || type == "FNDR"
    }

    /// Folders whose bundles must declare an icon to count as apps: the system's own helpers live there
    /// (SystemIntents, Language Chooser, rcd). Outside them a missing icon says nothing, and a third-party app
    /// without one is still an app the person can mean.
    public static let iconRequiredRoots: [String] = [
        "/System/Library/CoreServices",
        "/System/Library/PrivateFrameworks",
    ]

    /// Whether a bundle at `path` (a standardized absolute path) is in one of the `roots` or below it. A root
    /// matches whole path components: `/System/Library/CoreServicesX` is not inside `/System/Library/CoreServices`.
    public static func requiresIcon(atPath path: String, roots: [String] = iconRequiredRoots) -> Bool {
        roots.contains { root in
            let trimmed = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
            return path == trimmed || path.hasPrefix(trimmed + "/")
        }
    }

    /// Whether the bundle at `path` is an application the person opens. `LSUIElement` and `LSBackgroundOnly`
    /// exclude it anywhere; the missing icon excludes it only inside `roots`.
    public static func isUserFacing(infoPlist: [String: Any], path: String, roots: [String] = iconRequiredRoots) -> Bool {
        guard !isOn(infoPlist["LSUIElement"]), !isOn(infoPlist["LSBackgroundOnly"]) else { return false }
        return declaresIcon(infoPlist) || !requiresIcon(atPath: path, roots: roots)
    }

    /// Whether the bundle is an application the person opens: with an interface (not a UI element or a
    /// background-only app) and with an icon. This strict form ignores where the bundle is; the catalog uses
    /// ``isUserFacing(infoPlist:path:roots:)``.
    public static func isUserFacing(infoPlist: [String: Any]) -> Bool {
        !isOn(infoPlist["LSUIElement"]) && !isOn(infoPlist["LSBackgroundOnly"]) && declaresIcon(infoPlist)
    }
}
