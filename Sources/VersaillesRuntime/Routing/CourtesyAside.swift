import Foundation
import VersaillesCore

extension FastPathEngine {
    /// `transcript` without what is said only to be polite, when it is an order that this Mac does or answers by itself: "abre o Notas quando
    /// puder". Anything else is as it was said, since the model and whoever writes read every word: in "pede pra Ana me ligar quando puder" the
    /// last ones are of the message. An order that takes words of theirs ("por gentileza, anota ligar quando puder") loses only what opens it.
    ///
    /// The same for a partial and for the final: a draft counts only for the very words it was made from.
    func asAnOrder(_ transcript: Transcript) -> Transcript {
        let asked = withoutCourtesy(transcript)
        guard asked.text != transcript.text else { return transcript }
        if isDoneHere(asked) { return asked }
        let opened = withoutCourtesy(transcript, keepsTheEnd: true)
        return takesTheirWords(asked) || takesTheirWords(opened) ? opened : transcript
    }

    private func isDoneHere(_ asked: Transcript) -> Bool {
        var order = asked
        order.isFinal = true
        let decision = evaluate(transcript: order, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        // "Abre o site e toca o segundo": what is left after the first step is an order of this Mac too.
        if let rest = decision.remainder, decision.directWriteTitle == nil {
            order.text = rest
            return isDoneHere(order)
        }
        guard !takesTheirWords(asked) else { return false }
        if decision.route == .local { return true }
        let text = asked.text
        if let appResolver, WindowRequest.actions(for: text, front: nil, applications: CitedApplicationFinder(applications: appResolver, openBundleIDs: { [] })) != nil { return true }
        if videoRequest(in: order) != nil || playerRequest(order) != nil || webSearchQuery(in: order) != nil || AskedDeletion.thing(in: text) != nil || goingBack(in: text) != nil { return true }
        if AskedToWatch.plain(text) != nil || PlayByName.read(order, front: nil) != nil || ShownByName.Offer.place(askedFor: text) != nil { return true }
        if OrdinalReference.parse(text) != nil || OrdinalReference.position(inTheList: text) != nil || OrdinalReference.number(alone: text) != nil { return true }
        return SmallTalk.read(text) != nil || NameInTheSound.isAnsweredHere(text) || CalculatorRequest.read(text, locale: asked.locale) != nil
    }
}
