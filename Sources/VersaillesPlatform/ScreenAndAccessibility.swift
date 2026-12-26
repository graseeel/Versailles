import Foundation
import VersaillesCore

/// The desired screen-capture activity level.
public enum CaptureActivity: String, CaseIterable, Hashable, Codable, Sendable {
    case idle
    case active
}

/// The encoded image format requested from a screen source.
public enum CaptureFormat: Hashable, Codable, Sendable {
    case jpeg(quality: Double)
    case png
}

/// Configuration for one-shot or continuous screen capture.
public struct CaptureConfiguration: Hashable, Codable, Sendable {
    public var display: DisplayID?
    public var maxDimension: Int
    public var format: CaptureFormat
    public var idleFPS: Double
    public var activeFPS: Double
    public var changeThreshold: Double
    public var excludeOwnWindows: Bool
    public var showsCursor: Bool

    public init(
        display: DisplayID? = nil,
        maxDimension: Int,
        format: CaptureFormat,
        idleFPS: Double,
        activeFPS: Double,
        changeThreshold: Double,
        excludeOwnWindows: Bool,
        showsCursor: Bool
    ) {
        self.display = display
        self.maxDimension = maxDimension
        self.format = format
        self.idleFPS = idleFPS
        self.activeFPS = activeFPS
        self.changeThreshold = changeThreshold
        self.excludeOwnWindows = excludeOwnWindows
        self.showsCursor = showsCursor
    }
}

/// A portable source of display information and screen frames.
public protocol ScreenSource: Sendable {
    /// Returns connected displays.
    func displays() async throws -> [DisplayInfo]
    /// Captures one frame.
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame
    /// Streams frames when their change ratio passes the configured threshold.
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error>
    /// Changes capture activity between low-power idle and active high-frame-rate modes.
    func setActivity(_ level: CaptureActivity) async
    /// A picture may be asked for soon: whatever makes it quicker is done now, behind.
    func prepareCapture(_ config: CaptureConfiguration) async
    /// False while the person has not allowed pictures of the screen: none is asked for, and nothing waits for one.
    var isCaptureAllowed: Bool { get }
    /// Why the screen cannot be seen now, on a system that tells. Asked before each reading, so it has to be quick.
    var outOfReach: ScreenOutOfReach? { get }
}

extension ScreenSource {
    public func prepareCapture(_ config: CaptureConfiguration) async {}
    public var isCaptureAllowed: Bool { true }
    public var outOfReach: ScreenOutOfReach? { nil }
}

/// Constraints for an accessibility snapshot query.
///
/// The element with the keyboard focus is always part of the result, whatever the filters say, unless
/// `maxElements` is 0: keyboard input is only sent to a focused element that was seen and approved.
public struct AccessibilityQuery: Hashable, Codable, Sendable {
    public var app: AppRef?
    public var maxElements: Int
    public var maxDepth: Int
    public var interactiveOnly: Bool
    public var includeOffscreen: Bool
    public var roles: Set<ElementRole>?
    /// What a page shows is narrowed to what is pressed or dragged: its buttons, sliders, fields and links. The window
    /// around it is read whole, and so is an application with no page.
    public var controlsOnly = false
    /// A window with a page is of no use to who asks: the reading leaves out what the page holds, and says that it was cut short.
    public var stopsAtPage = false
    /// Of what a web page shows, up to this many elements are read while the reading is still quick; `maxElements`
    /// limits everything else. Nil: `maxElements` for that too.
    public var maxShownInPage: Int?
    /// What becomes of the elements read.
    public var record = Record.steps
    /// For a reading of everything that is only looked at: names it, so that one cut short goes on from where it stopped
    /// when it is asked for again. The limits then hold for each part.
    public var sweep: UUID?

    public enum Record: String, Hashable, Codable, Sendable {
        /// The steps that follow point at them.
        case steps
        /// Kept beside the ones steps point at, numbered apart; the reading waits for no other.
        case beside
        /// Only looked at; the reading waits for no other.
        case nothing
    }

    public init(
        app: AppRef? = nil,
        maxElements: Int,
        maxDepth: Int,
        interactiveOnly: Bool,
        includeOffscreen: Bool,
        roles: Set<ElementRole>? = nil,
        maxShownInPage: Int? = nil
    ) {
        self.app = app
        self.maxElements = maxElements
        self.maxShownInPage = maxShownInPage
        self.maxDepth = maxDepth
        self.interactiveOnly = interactiveOnly
        self.includeOffscreen = includeOffscreen
        self.roles = roles
    }

    /// The same query without its limit of elements, for what a sweep read in several parts.
    public var unlimited: Self {
        var query = self
        query.maxElements = .max
        return query
    }

    /// The window of `app` and the focus, without the tree: it waits for no other reading.
    public init(shortCheckOf app: AppRef) {
        self.init(app: app, maxElements: 2, maxDepth: 0, interactiveOnly: false, includeOffscreen: false)
        record = .beside
    }
}

/// A platform accessibility-tree change notification.
public struct AccessibilityChange: Hashable, Codable, Sendable {
    /// The kind of accessibility change.
    public enum Kind: String, CaseIterable, Hashable, Codable, Sendable {
        case treeChanged
        case focusChanged
        case valueChanged
        case windowCreated
        case windowClosed
        case applicationActivated
        case applicationDeactivated
    }

    public var kind: Kind
    public var app: AppRef?
    public var element: ElementID?
    public var at: Date

    public init(kind: Kind, app: AppRef? = nil, element: ElementID? = nil, at: Date) {
        self.kind = kind
        self.app = app
        self.element = element
        self.at = at
    }
}

/// The application in front, with Versailles itself kept apart from "unknown".
///
/// `AccessibilityReader.frontmostApplication()` answers nil both when nothing could be determined and
/// when Versailles is in front (it never sends accessibility requests to its own process). Consumers that
/// must tell the two apart, such as the observer feeding the safety gate, read this value instead.
public enum FrontmostResolution: Hashable, Sendable {
    /// Another application is in front.
    case external(AppRef)
    /// Versailles itself is in front; it is never observed through accessibility.
    case ownProcess(AppRef)
    /// No application could be determined.
    case unknown

    /// The application in front, own process included; nil only when unknown.
    public var application: AppRef? {
        switch self {
        case let .external(app), let .ownProcess(app): app
        case .unknown: nil
        }
    }
}

/// Reads accessibility trees and performs accessibility actions while owning platform element handles.
///
/// Own process: an implementation never sends an accessibility request to Versailles' own process.
/// For it, `frontmostApplication()` is nil, `frontmostResolution()` is `.ownProcess`, `snapshot` is an
/// empty snapshot of the own application, a hit test over an own window is a synthetic own surface without
/// a handle, and `changes(for:)` finishes at once (`docs/arquitetura/contratos.md`).
/// `AccessibilityReader.perform` sent the action, and the application answered with an error that does not
/// prove it refused: the element left during the action, or a generic failure.
/// The action may have happened, so it must not be repeated another way, such as a real click.
public enum AccessibilityActionError: Error, Hashable, Sendable {
    case unconfirmed(ElementID, action: String)
    /// The action was never sent: the check that comes before it failed (the application did not answer the
    /// question of which actions the element offers). Nothing happened, so unlike ``unconfirmed(_:action:)``
    /// this is a plain failure and never "may have worked".
    case notSent(ElementID, action: String)
}

/// What an element says of itself in one short question, to tell whether an action changed it. Never the text of a field.
public struct ElementSigns: Hashable, Sendable {
    /// The element is not there any more.
    public var isGone: Bool
    /// The address of a page (`PageAddress`), and whether it is all loaded.
    public var address: UInt64?
    public var isLoaded: Bool?
    public var isSelected: Bool?
    /// The state of a switch, and the name, as numbers that only tell one from another.
    public var state: Double?
    public var name: Int?

    public init(isGone: Bool = false, address: UInt64? = nil, isLoaded: Bool? = nil, isSelected: Bool? = nil,
                state: Double? = nil, name: Int? = nil) {
        (self.isGone, self.address, self.isLoaded) = (isGone, address, isLoaded)
        (self.isSelected, self.state, self.name) = (isSelected, state, name)
    }

    /// Whether `later` tells of a change. A page that ends loading was already on its way, and what only one of the two
    /// knows says nothing.
    public func changed(to later: ElementSigns) -> Bool {
        func differ<Value: Equatable>(_ old: Value?, _ new: Value?) -> Bool {
            guard let old, let new else { return false }
            return old != new
        }
        if later.isGone { return !isGone }
        return differ(address, later.address) || (isLoaded == true && later.isLoaded == false)
            || differ(isSelected, later.isSelected) || differ(state, later.state) || differ(name, later.name)
    }
}

public protocol AccessibilityReader: Sendable {
    /// Returns the frontmost application, when one exists; nil when unknown or when Versailles is in front.
    func frontmostApplication() async throws -> AppRef?
    /// Returns the frontmost application, telling Versailles itself apart from an unknown answer.
    func frontmostResolution() async throws -> FrontmostResolution
    /// Where the window of `app` in front of all others is, from the system alone: nothing is asked of `app`. Nil when
    /// another application's window is in front of it, or the system does not say; with `point`, also when the mouse would
    /// reach something else there.
    func windowInFront(of app: AppRef, at point: Point?) async -> Rect?
    /// The windows over the one that holds `element`, or over the window of `app` in front. Asked only once a point was
    /// found covered. Nil when the reader cannot tell: nothing then moves to another place.
    func windowCover(over element: ScreenElement) async -> WindowCover?
    func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover?
    /// Whether a click at `point`, inside `element`, would press another control that `element` holds: the button of a card,
    /// not the card. Asked before a click moves to another part of its target. True when that cannot be told.
    func isAnotherControl(at point: Point, inside element: ScreenElement) async -> Bool
    /// Captures an accessibility snapshot matching a query.
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot
    /// Returns the deepest known element at a global screen point.
    func element(at point: Point) async throws -> ScreenElement?
    /// Returns the deepest element of `app` at a global screen point. The request is addressed to `app`
    /// alone, so callers that know the target application should prefer this to `element(at:)`.
    func element(at point: Point, in app: AppRef) async throws -> ScreenElement?
    /// Binds an element approved from an earlier snapshot to its live handle, without reading the tree again.
    ///
    /// Re-reads that one element and throws `ApprovedElementError` unless it is still the approved one
    /// (`ElementIdentity`). The result carries the live attributes and an id that names this very handle in
    /// `perform`, `setValue` and `focus`, even if a later snapshot reuses the approved id for another control.
    /// Passing that result back checks the same handle again, against its last attributes, and keeps its id.
    func pin(_ approved: ScreenElement) async throws -> ScreenElement
    /// `pin`, plus proof that a real click at `point` would reach the element or something inside it.
    /// Throws `ApprovedElementError.covered` when anything else is there.
    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement
    /// Performs a named accessibility action on an element.
    func perform(_ actionName: String, on element: ElementID) async throws
    /// Sets the value of an element.
    func setValue(_ value: String, on element: ElementID) async throws
    /// Moves accessibility focus to an element.
    func focus(_ element: ElementID) async throws
    /// Selects a list row or cell the way a click on it would, without the mouse: its own `AXSelected`, or the
    /// selected rows of the list that holds it, whichever the application lets be set. Throws
    /// `VersaillesError.unsupported` when neither can be set, before anything was changed.
    func select(_ element: ElementID) async throws
    /// Streams accessibility changes, optionally scoped to one application.
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange>
    /// Reads once more the value and the focus of a field just written into (`element`, as `pin` returned it),
    /// without checking its identity again. `WrittenFieldReading.notRead` for secure or masked fields, and from
    /// readers that cannot (the default).
    func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading
    /// The element of `app` that has the keyboard focus right now, read on its own: no tree, and no handle or id of
    /// the last snapshot changes. Its id names nothing. Nil when unknown, and from readers that cannot (the default).
    func focusedElementNow(in app: AppRef) async throws -> ScreenElement?
    /// The element of `approved`'s app that has the keyboard focus now, only when it is in the same window as
    /// `approved`, an element this reader pinned (a sheet or a dialog is another window). Nil otherwise, and from
    /// readers that cannot tell (the default).
    func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement?
    /// The element that has the keyboard focus now, pinned under an id of its own, when it is in the window `approved` was
    /// read in. `approved` itself may be gone: this is for a page that puts another field in its place. Nil for a secure
    /// or masked field, for a focus somewhere else, and from readers that cannot tell (the default).
    func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement?
    /// A way to ask those elements of the last reading, again and again, what they say of themselves: one short question
    /// each, on the very elements, whatever is read meanwhile. In the order given, nil for one that does not answer.
    /// Nil from readers that cannot (the default).
    func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])?
    /// What stands around `approved`, an element of the last reading, read now: its dialog, its form or what is beside it, with whatever
    /// holds them up to the window. `approved` keeps its id there. Nil when it is no longer the one approved, when that part could not be
    /// read whole in a moment, and from readers that cannot (the default).
    func surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot?
    /// The address of the link `approved`, an element of the last reading, asked of it now and only of it. Nil when it is no
    /// longer the one approved, when it has none, and from readers that cannot (the default).
    func address(of approved: ScreenElement) async -> URL?

    /// Puts the cursor, or the selection, of a text field where `placement` says, and tells what goes before the text typed
    /// next (`TextPlacement.selection`). Only what is returned was selected, checked after it was asked for. Nil when that is
    /// not sure, for a secure or masked field, and from readers that cannot (the default): something else may be selected then.
    func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection?
    /// What is selected in `approved`, a text or a list of the last reading, asked of it now. Nil for a secure or masked field, when
    /// it does not say or is no longer the one approved, and from readers that cannot (the default).
    func selection(in approved: ScreenElement) async -> ElementSelection?
    /// Whether what is chosen in the window of `app` has no bin to go to when it is deleted, as a file of a USB stick on Windows. False when
    /// nobody knows, and from readers that cannot (the default).
    func deletesForGood(in app: AppRef) async -> Bool
    /// Every text field of the page that holds `approved`, or of its window when no page does, in sight or not, with what each one
    /// holds. Nil when a part of it did not answer in time, and from readers that cannot (the default).
    func textFields(around approved: ScreenElement) async -> [ScreenElement]?
    /// What is selected in a text field that holds `value`, in UTF-16 units of it; empty when it is only the cursor. Nothing changes in
    /// the field. Nil when the application does not say, or selects other words than the ones there; for a secure field; and from readers
    /// that cannot (the default).
    func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>?
    /// Whether `readWrittenField` can read at all; without it, nothing waits to read a field after writing.
    var readsWrittenFields: Bool { get }

    /// Whether the change notifications of `app` are registered now; nil when the reader cannot tell. For the log
    /// of why a wait ran out: it decides nothing.
    func observesChanges(of app: AppRef) -> Bool?

    /// How many milliseconds registering the notifications of `app` took; nil when unknown. For the same log.
    func observationInstallMilliseconds(of app: AppRef) -> Int?
}

extension AccessibilityReader {
    public func observesChanges(of app: AppRef) -> Bool? { nil }
    public func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? { nil }
    public func address(of approved: ScreenElement) async -> URL? { nil }
    public func selection(in approved: ScreenElement) async -> ElementSelection? { nil }
    public func deletesForGood(in app: AppRef) async -> Bool { false }
    public func textFields(around approved: ScreenElement) async -> [ScreenElement]? { nil }
    public func windowInFront(of app: AppRef, at point: Point?) async -> Rect? { nil }
    public func windowCover(over element: ScreenElement) async -> WindowCover? { nil }
    public func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? { nil }
    public func surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot? { nil }
    public func isAnotherControl(at point: Point, inside element: ScreenElement) async -> Bool {
        guard let hit = try? await self.element(at: point) else { return true }
        return hit.id != element.id && hit.role.isControl
    }
    public func observationInstallMilliseconds(of app: AppRef) -> Int? { nil }

    /// Default for readers that cannot recognize their own process: nil from `frontmostApplication()`
    /// is unknown.
    public func frontmostResolution() async throws -> FrontmostResolution {
        guard let app = try await frontmostApplication() else { return .unknown }
        return .external(app)
    }

    /// Default for readers that cannot read one element again: nothing is checked after writing.
    public func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        .notRead
    }

    /// Default for readers that cannot read the focus alone.
    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? { nil }
    public func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? { nil }
    public func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? { nil }

    /// Default for readers that cannot move the cursor.
    public func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? { nil }
    public func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? { nil }

    /// Default for readers that cannot read one element again.
    public var readsWrittenFields: Bool { false }

    /// Default for readers that cannot select: the caller clicks instead.
    public func select(_ element: ElementID) async throws {
        throw VersaillesError.unsupported("This accessibility reader cannot select elements")
    }

    /// Default for readers that keep no element handles: fails closed, so nothing is acted on by id alone.
    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        throw VersaillesError.unsupported("This accessibility reader cannot act on approved elements")
    }

    /// Default for readers whose hit test cannot tell what contains what: the element hit must itself be the
    /// approved one.
    public func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        let live = try await pin(approved)
        guard let hit = try await element(at: point), ElementIdentity.mismatch(approved: live, live: hit) == nil else {
            throw ApprovedElementError.covered(approved.id)
        }
        return live
    }

    /// Default for readers without a per-application hit test: the global hit, unless it is known to
    /// belong to another application.
    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        guard let hit = try await element(at: point) else { return nil }
        if let owner = hit.app, owner.pid != app.pid { return nil }
        return hit
    }
}
