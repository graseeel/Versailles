import Foundation

/// Where pressing "Enviar" may do more than send: under "Será cobrado R$ 50,00", in a form with a card in it, or where sending
/// accepts terms. It decides what still asks when the person chose not to be asked without the shortcut.
public enum SendingPlace {
    /// - Parameters:
    ///   - dialog: what the dialog around the button says; nil when there is none.
    ///   - elements: the screen, in reading order. Posts and messages say anything, so there a payment is told by its controls,
    ///     and terms by the sentence of a form.
    public static func doesMoreThanSend(dialog: String?, elements: [ScreenElement]) -> Bool {
        if let dialog, [.pay, .erase].contains(DialogPurpose.read(dialog))
            || SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.normalized(dialog), ["termos", "terms"]) { return true }
        let hasPage = elements.contains { $0.rawRole == "AXWebArea" }
        var page: Int?, row: Int?
        for element in elements {
            if let depth = page, element.depth <= depth { page = nil }
            if let depth = row, element.depth <= depth { row = nil }
            if page == nil, element.rawRole == "AXWebArea" { page = element.depth }
            if row == nil, [.row, .cell].contains(element.role) { row = element.depth }
            // A button that some extension put beside the address says nothing of the page.
            if hasPage, page == nil { continue }
            switch element.role {
            // What is written in a field is the person's. Its name says what it is for.
            case .textField, .textArea: if isForAPayment(element) || isAWayToPay(element, chosen: nil) { return true }
            case .comboBox: if isForAPayment(element) || isAWayToPay(element, chosen: element.value) { return true }
            case .radio, .popUpButton: if isAWayToPay(element, chosen: element.value) { return true }
            // In a list of messages the box of each one has its subject for a name: "Fatura do cartão".
            case .checkbox: if row == nil, isAWayToPay(element, chosen: nil) { return true }
            case .staticText: if [element.value, element.label, element.title].contains(where: { $0.map(saysItAccepts) == true }) { return true }
            default: continue
            }
        }
        return false
    }

    private static func isForAPayment(_ field: ScreenElement) -> Bool {
        PaymentAndIdentityData.isBlockedField(field, flows: [.checkout]) || ConfirmationCategoryPolicy.isPaymentDetail(field)
    }

    private static func isAWayToPay(_ element: ScreenElement, chosen: String?) -> Bool {
        [element.title, element.label, element.placeholder, element.help, chosen].contains { $0.map(SubscriptionButton.isAWayToPay) == true }
    }

    /// "Ao se cadastrar, você concorda com…", "By signing up, you agree to…".
    private static func saysItAccepts(_ text: String) -> Bool { SecretPatternMatcher.containsMatch(regex: accepting, in: text) }
    private static let accepting = try? NSRegularExpression(
        pattern: #"\bao (se )?\p{L}+[aei]r\b.{0,80}\b(voc[eê] (concorda|aceita|declara|autoriza)|concordo|aceito|declaro|autorizo)\b"#
            + #"|\bby \p{L}+ing\b.{0,80}\b(you|i) (agree|accept|consent|acknowledge|authorize)\b"#, options: [.caseInsensitive])
}
