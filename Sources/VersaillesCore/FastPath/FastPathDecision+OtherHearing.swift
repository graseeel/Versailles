extension FastPathDecision {
    /// The grammar does it now, with no model and no question back.
    public var isDoneAtOnce: Bool { route == .local && clarification == nil }

    /// Whether these words, which another recognizer wrote of the same sound, may stand in the place of `heard`:
    /// - `heard` has an order in it, or is a question to the assistant: only for the same verb with its object misheard
    ///   ("fecha genial", "fecha a janela"). Anything else is a request the model understands as it is;
    /// - `heard` has neither: for what can be taken back, always. For the rest, only when nothing was heard or it is plainly
    ///   in another language ("Besser sagen"). Talk is not nothing: "me passa o sal" closes no window;
    /// - and never when they leave more than one word out: they are then a piece of what was said.
    public func mayStand(for heard: String, saying request: String, isAnotherLanguage: (String) -> Bool) -> Bool {
        let words = CalledByName.words(heard).count
        guard CalledByName.words(request).count >= words - 1 else { return false }
        if let order = CalledByName.order(in: heard) {
            return CalledByName.order(in: request).map { CalledByName.isSameVerb($0, order) } == true
        }
        if StandaloneQuestion.reading(heard) == .forTheAssistant { return false }
        return words == 0 || consequences(saying: request).isEmpty || isAnotherLanguage(heard)
    }

    /// What these words close, send, delete, buy or pay, and what the safety gate always asks the person about. Read from
    /// the words and from what the grammar makes of them: "fecha o Safari" says it, and Command-W does it.
    func consequences(saying request: String, on system: HostSystem = .current) -> Set<ConfirmationCategory> {
        var all = ConfirmationCategoryPolicy.requestedCategories(in: request).subtracting([.copyAndPaste])
        switch intent {
        case .close, .closeTab: all.insert(.closeOrQuit)
        // Others see all of it but what is kept for oneself.
        case let .item(request) where request.action != .save: all.insert(.sendOrPublish)
        default: break
        }
        for action in actions {
            switch action {
            case let .press(combo):
                switch combo.key {
                case "w" where combo.modifiers.contains(.command), "q" where combo.modifiers.contains(.command): all.insert(.closeOrQuit)
                case _ where combo.mayDelete(on: system): all.insert(.deleteRecoverably)
                case "return": all.insert(.sendOrPublish)
                default: break
                }
            case let .openApplication(name):
                switch RiskClassifier.explicitConfirmationReason(name: name, bundleIdentifier: nil) {
                case .install?: all.insert(.passwordManagersAndInstallers)
                case .remoteCodeExecution?: all.insert(.terminalAndSystemSettings)
                // The settings open unasked for whoever names them.
                default: if KnownApplications.isPasswordManager(name, name: name) { all.insert(.passwordManagersAndInstallers) }
                }
            default: break
            }
        }
        return all
    }
}
