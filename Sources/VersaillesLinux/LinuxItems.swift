import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// For a new item that the program in front does not make. The shell keeps the windows from front to back.
struct LinuxOpenApplications: OpenApplicationsListing {
    func openApplications() async -> [AppRef] { (try? await LinuxApplicationController().runningApplications()) ?? [] }
}

/// The programs of GNOME have no menus to read, so what each one is for, in its own file, tells what its Control-N makes: one
/// that is neither for documents nor for messages has at most another window to give, and a note typed there would be lost.
struct LinuxNewItemProbe: NewItemMenuProbing {
    var entries = DesktopEntries.shared

    func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
        guard let entry = entries.entry(app.bundleID), ApplicationDeclaration.declaration(for: entry.categories) == nil,
              entry.categories.isDisjoint(with: ["Calendar", "ContactManagement", "ProjectManagement", "TextTools"]) else { return nil }
        return "New Window"
    }
}
