import Foundation

/// What the person's own words ask to delete, for a deleting key that a model chose with nothing chosen before it: such a key goes
/// only to what they speak of. It lets nothing through by itself: the gate still judges the step.
public enum AskedDeletion {
    /// Some of the text the person is in ("apaga isso", "delete the last line"), and no thing that is kept on its own: a note, a
    /// file, one of the names in `listed`.
    public static func isOfText(_ requestText: String?, besides listed: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteText(besides: listed)
    }

    /// A thing that is kept on its own, and so never the text of a field: "apaga a nota Compras", "delete this email", one of `listed`.
    public static func isOfAnItem(_ requestText: String?, among listed: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteAnItem(among: listed)
    }

    /// The one item that is selected, called `name`: pointed at ("apaga esse arquivo", "put it in the trash") or named whole, and none
    /// of the `others` in its list.
    public static func isOfSelectedItem(_ requestText: String?, named name: String?, among others: [String]) -> Bool {
        RequestIntent(requestText).asksToDeleteWhatIsSelected(named: name, among: others)
    }
}
