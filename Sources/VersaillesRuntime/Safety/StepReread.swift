import VersaillesCore
import VersaillesPlatform

/// What was asked of the application itself for the step being judged, once: the reading of the screen says nothing of a selection
/// in a text, and may have left fields out. It holds text of the screen, so it is neither logged nor encoded.
public struct StepReread: Sendable, Hashable {
    /// Whether some text field of the page, or of the window, around the button pressed may have something written in it. Nil when
    /// nobody asked, or when a part of them did not answer.
    public var isSomethingWritten: Bool?
    /// In the field that takes the keys.
    public var selectedText = StepSurroundings.SelectedText.unknown
    /// In the list that takes the key, the items out of sight too.
    public var selectedItems: StepSurroundings.SelectedItems?
    /// What the step deletes goes to no bin (`AccessibilityReader.deletesForGood`).
    public var hasNoBin = false

    public init(
        isSomethingWritten: Bool? = nil, selectedText: StepSurroundings.SelectedText = .unknown,
        selectedItems: StepSurroundings.SelectedItems? = nil, hasNoBin: Bool = false
    ) {
        self.isSomethingWritten = isSomethingWritten
        self.selectedText = selectedText
        self.selectedItems = selectedItems
        self.hasNoBin = hasNoBin
    }

    /// Asks what `action` needs, which for most is nothing: a text or a list about to change, and the fields around a button that
    /// answers when the reading left something out.
    public static func of(
        _ action: Action, on snapshot: AccessibilitySnapshot, with reader: any AccessibilityReader, of system: HostSystem = .current
    ) async -> StepReread? {
        var again = await told(action, on: snapshot, by: reader, of: system)
        let deletes = switch action {
        case let .press(combo): DeletingKeyGuard.deletes(combo, on: snapshot, of: system)
        case let .performElementAction(_, name): AskedDeletion.deletes(name)
        default: false
        }
        if deletes, await reader.deletesForGood(in: snapshot.app) {
            again = again ?? StepReread()
            again?.hasNoBin = true
        }
        return again
    }

    private static func told(
        _ action: Action, on snapshot: AccessibilitySnapshot, by reader: any AccessibilityReader, of system: HostSystem
    ) async -> StepReread? {
        switch action {
        case let .click(.element(id), .left, 1), let .performElementAction(id, "AXPress"):
            guard snapshot.truncated || snapshot.offscreenLeftOut == true, let button = snapshot.elements.first(where: { $0.id == id }),
                  OpeningButton.kind(of: button) == .writing, let fields = await reader.textFields(around: button) else { return nil }
            // One that finds fewer than the screen shows did not find them all.
            guard fields.count >= StepSurroundingsReader.textFields(around: button, in: snapshot).count else { return nil }
            return StepReread(isSomethingWritten: fields.contains(where: StepSurroundingsReader.mayHoldADraft))
        case .press, .typeText:
            guard let place = StepSurroundingsReader.holderOfTheSelection(action, in: snapshot, of: system) else { return nil }
            switch await reader.selection(in: place) {
            case let .items(count, first)?: return StepReread(selectedItems: .init(count: count, firstName: first, isNameHidden: true))
            case let .text(text)?:
                // Where the reading hides what the field holds, a part of it is hidden too.
                return StepReread(selectedText: text.isEmpty ? .nothing
                    : .something(StepSurroundingsReader.isReadable(place.value) ? text : nil))
            case nil: return nil
            }
        default: return nil
        }
    }
}
