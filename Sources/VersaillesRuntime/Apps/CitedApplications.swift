import Foundation
import VersaillesCore

/// An application of this Mac, not the one in front, whose name is in the person's request.
public struct CitedApplication: Hashable, Sendable {
    public var displayName: String
    public var bundleID: String
    public var isOpen: Bool

    public init(displayName: String, bundleID: String, isOpen: Bool) {
        self.displayName = displayName
        self.bundleID = bundleID
        self.isOpen = isOpen
    }
}

/// Finds the applications a request names, on this Mac.
///
/// The planner only sees the screen in front: asked to go back to an open app and do something there, it answered that
/// no such app was on the screen (field test, 21/12/2026). Only the names the person said leave this boundary, never
/// the list of installed or open applications.
public struct CitedApplicationFinder: Sendable {
    private let applications: any FastPathApplicationResolving
    private let openBundleIDs: @Sendable () -> Set<String>

    private static let longestName = 4
    private static let mostCited = 3

    public init(
        applications: any FastPathApplicationResolving,
        openBundleIDs: @escaping @Sendable () -> Set<String>
    ) {
        self.applications = applications
        self.openBundleIDs = openBundleIDs
    }

    /// The application `name`, as written, is the whole name of; the one in front too. One that is not open counts only when
    /// it was written as a name, as in `cited`.
    func application(named name: String) -> CitedApplication? {
        guard let application = applications.application(wholeNamed: name) else { return nil }
        let isOpen = openBundleIDs().contains(application.bundleID)
        guard isOpen || name.first?.isUppercase == true else { return nil }
        return CitedApplication(displayName: application.displayName, bundleID: application.bundleID, isOpen: isOpen)
    }

    /// In the order they were said, the longest name first where two start at the same word. Whole names only: a word
    /// that merely starts or resembles an app's name is not a citation.
    ///
    /// The app in front is left out: the prompt says which it is. One that is not open counts only when it was written
    /// as a name, with a capital: many apps are called by a common word.
    public func cited(in requestText: String, front: AppRef?) -> [CitedApplication] {
        let words = requestText.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        var found: [CitedApplication] = []
        var open: Set<String>?
        var index = 0
        while index < words.count, found.count < Self.mostCited {
            var length = min(Self.longestName, words.count - index)
            while length > 0 {
                let name = words[index..<index + length].joined(separator: " ")
                if let application = applications.application(wholeNamed: name) {
                    let running = open ?? openBundleIDs()
                    open = running
                    let isOpen = running.contains(application.bundleID)
                    if application.bundleID != front?.bundleID, isOpen || name.first?.isUppercase == true,
                       !found.contains(where: { $0.bundleID == application.bundleID }) {
                        found.append(CitedApplication(displayName: application.displayName, bundleID: application.bundleID, isOpen: isOpen))
                    }
                    break
                }
                length -= 1
            }
            index += max(1, length)
        }
        return found
    }
}
