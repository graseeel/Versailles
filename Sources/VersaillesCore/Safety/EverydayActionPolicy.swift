import Foundation

/// Clicks and keys that run without a question although the gate would ask (voice test of 21/12/2026, 15h25:
/// the click on a video and the Space that plays it each asked).
///
/// It covers only steps the classifier ties to no kind of action:
/// - a click or `AXPress` on a known, enabled control that shows no words, on an ordinary surface;
/// - a click at a point where nothing can be read, in an application known to work on documents (`.documentEditing`);
/// - a plain key (Space, arrows, letters), also when the focused element cannot be read;
/// - a common shortcut (`CommonActionPolicy.isCommonShortcut`), reloading, saving, full screen and moving by word;
/// - a digit, when the focus was read and is no protected field, or when the person said that digit;
/// - going to the start or the end of what is in front, unless a loudspeaker may have asked;
/// - for whoever asks from near the Mac, the folders of the Finder's Go menu, the Return that lets the name of an item of the
///   Finder be written, arranging windows, and the look of a text.
///
/// Sending, closing, quitting, copying and pasting are never decided here, whatever the focus: they belong to
/// `ConfirmationCategoryPolicy`, which lets them run when the person's own words asked for them. The one key it does not
/// know is Safari's "Close Other Tabs", which here follows the words too. A step with
/// any reason of its own (send, payment, data loss, install...) is refused by the same rule.
enum EverydayActionPolicy {
    /// Whether `step`, which the gate would confirm, runs without a question.
    ///
    /// - Parameters:
    ///   - strongContamination: an injection signal or any contamination stronger than screen reading.
    ///   - requestText: the person's own words for this turn.
    ///   - speaker: who may have said them.
    static func runsWithoutQuestion(
        _ step: ActionStep,
        risk: RiskLevel,
        reasons: [SafetyReason],
        context: SafetyContext,
        strongContamination: Bool,
        requestText: String?,
        speaker: RequestSpeaker
    ) -> Bool {
        let target = context.target
        if step.origin != .untrusted, !strongContamination, target.app != nil, !target.isSystemSecurityDialog,
           !target.isOwnConfirmationUI, Set(reasons).isSubset(of: [.contaminatedSession]), risk <= .low,
           onlyLooks(step.action, context: context)
            || (target.isSystemSettingsSurface && isAskedInSettings(step.action, target: target, requestText: requestText)) {
            return true
        }
        guard step.origin != .untrusted, !strongContamination,
              target.app != nil,
              !target.isShellSurface,
              !target.isSystemSettingsSurface,
              !target.isPasswordManagerSurface,
              !target.isSystemSecurityDialog,
              !target.isOwnConfirmationUI,
              !SafetyTextAnalysis.isSecureTextField(target),
              !target.isFocusedElementSecure else { return false }

        let own = Set(reasons).subtracting([.contaminatedSession])
        switch step.action {
        case let .click(place, _, _):
            // A point of the picture where nothing can be read. In a store, an installer or a call it could buy, install or
            // dial, so being one of the system's own applications is not enough.
            if case .point = place, target.element == nil {
                return risk <= .medium && own == [.unknownTarget] && target.sensitiveFlows.isEmpty
                    && target.editsDocuments && !target.isWebPage
            }
            return risk == .low && own.isEmpty && isHarmlessControl(target)
        case let .performElementAction(_, name):
            return SafetyTextAnalysis.normalized(name) == "axpress"
                && risk == .low && own.isEmpty && isHarmlessControl(target)
        case let .press(combo):
            // An unknown focus is the only thing that may be wrong with the key.
            return own.isSubset(of: [.unknownTarget]) && isHarmlessKey(combo, context: context, requestText: requestText, speaker: speaker)
        default:
            return false
        }
    }

    /// Scrolling, a click in a text, Space (a preview, the next page), Cmd+O and Cmd+Down (open the selected item) in any application. Space
    /// on a focused button presses it, so it is judged as that click.
    private static func onlyLooks(_ action: Action, context: SafetyContext) -> Bool {
        switch action {
        case .scroll:
            return true
        case .click:
            // In a text: it only puts the cursor there, in a conversation or a form too.
            return !context.target.isPasswordManagerSurface && !SafetyTextAnalysis.isSecureTextField(context.target)
                && !context.target.sensitiveFlows.contains(.browserPermission)
                && context.target.element.map { textRoles.contains($0.role) } == true
        case let .press(combo):
            guard !context.target.isPasswordManagerSurface else { return false }
            if combo.modifiers == [.command] { return ["o", "down", "up"].contains(combo.key) }
            guard combo.key == "space", combo.modifiers.isSubset(of: [.shift]), let element = context.target.element,
                  !SafetyTextAnalysis.isSecureTextField(context.target),
                  !context.target.isFocusedElementSecure else { return false }
            return textRoles.contains(element.role) || ItemName.isName(element)
                || (![.button, .checkbox, .radio, .other].contains(element.role)
                    && RiskClassifier.classifyClickLike(context: context).0 <= .low)
        default:
            return false
        }
    }

    /// In the settings, typing and searching what the person asked for.
    private static func isAskedInSettings(_ action: Action, target: TargetContext, requestText: String?) -> Bool {
        let said: String?
        switch action {
        case let .press(combo) where combo.key == "return" && combo.modifiers.isEmpty:
            guard SafetyTextAnalysis.isSearchField(target.element) else { return false }
            said = target.element?.value
        case let .typeText(text, _), let .setValue(_, text): said = text
        case .click, .performElementAction: said = SafetyTextAnalysis.visibleLabel(target.element)
        default: return false
        }
        return said.map { RequestIntent(requestText).asksAbout(SafetyTextAnalysis.normalized($0)) } ?? false
    }

    /// A known control in no sensitive flow whose label, if any, says nothing risky. In a conversation an
    /// unnamed button may be Send, so it keeps its question.
    private static func isHarmlessControl(_ target: TargetContext) -> Bool {
        guard let element = target.element, target.sensitiveFlows.isEmpty else { return false }
        let label = SafetyTextAnalysis.visibleLabel(element)
        guard !label.isEmpty, !label.contains(where: { $0.isLetter || $0.isNumber }) else { return true }
        // A label made only of symbols does say something ("✈" sends, "🗑" deletes): only player marks pass.
        return label.unicodeScalars.allSatisfy {
            playerSymbols.contains($0) || $0.properties.isWhitespace || $0.properties.isVariationSelector
        }
    }

    /// Player marks, and more or less of something.
    private static let playerSymbols = Set("+−-▶►⏵⏸⏯⏹⏺⏭⏮⏩⏪🔇🔈🔉🔊⛶".unicodeScalars)

    private static func isHarmlessKey(
        _ combo: KeyCombo, context: SafetyContext, requestText: String?, speaker: RequestSpeaker
    ) -> Bool {
        let target = context.target
        if let command = combo.windowsCommand { return isHarmless(command, target, speaker) }
        let isShortcut = CommonActionPolicy.isCommonShortcut(combo, in: target.app, webPage: target.isWebPage)
            || isReversibleShortcut(combo)
        let isNavigation = navigationKeys.contains(combo.key) && combo.modifiers.isSubset(of: [.shift])
        // Moving around or finding something in a conversation sends nothing.
        if isShortcut || isNavigation { return target.sensitiveFlows.isSubset(of: [.messaging]) }
        // Going to the start or the end of a document that is being written only moves where one is.
        if speaker != .loudspeaker && goesToAnEnd(combo) { return target.sensitiveFlows.isSubset(of: [.messaging, .documentEditing]) }

        let isInText = target.element.map { textRoles.contains($0.role) } == true && target.sensitiveFlows.isSubset(of: [.messaging])
        let isNear = [.person, .caller, .anyone].contains(speaker)
        // "Aperta delete" in a text takes away a letter or a word, and so does "apaga o coração". Undo brings it back.
        if ["delete", "forward-delete"].contains(combo.key), combo.modifiers.isSubset(of: [.option]), isInText {
            let intent = RequestIntent(requestText)
            // Words that may be for somebody else have to say the field: "limpa esse campo", and not "limpa isso".
            return target.isDictated(combo, by: intent) || isNear && intent.asksToTakeAway || speaker == .overheard && intent.asksToEmptyAField
        }
        // Selecting to the end of the line or of the text.
        if isInText, isNear, combo.modifiers == [.command, .shift], ["up", "down", "left", "right"].contains(combo.key) { return true }
        if isNear, opensAFolder(combo, in: target.app) || startsRenaming(combo, target) { return true }
        if isNear, duplicatesAsAsked(combo, target, requestText) { return true }
        // On Windows Control goes to the application.
        if isNear, target.system == .mac && arrangesWindows(combo) || onlyShows(combo, target) || isInText && changesTheLook(combo, target) { return true }
        if isNear, combo.key == "w", combo.modifiers == [.command, .option], target.app?.bundleID?.lowercased() == "com.apple.safari",
           RequestIntent(requestText).asksToCloseTheOtherTabs { return true }

        // Return sends or submits and Delete deletes. A character written in the text box of a conversation is
        // the message, not its sending.
        let writesAMessage = target.sensitiveFlows == [.messaging] && target.element.map { textRoles.contains($0.role) } == true
        guard combo.modifiers.isSubset(of: [.shift]), target.sensitiveFlows.isEmpty || writesAMessage,
              !["return", "enter", "delete", "forward-delete"].contains(combo.key) else { return false }
        // A card number could be keyed one digit at a time into a field nobody could read.
        if combo.key.allSatisfy(\.isNumber) {
            let focusIsKnown = target.element != nil
                && !PaymentAndIdentityData.isBlockedField(target.element, flows: target.sensitiveFlows)
            return focusIsKnown || RequestIntent(requestText).says(digit: combo.key)
        }
        // Space on a focused control presses it, so it is judged as that click.
        if combo.key == "space", let element = target.element, !textRoles.contains(element.role) {
            let click = RiskClassifier.classifyClickLike(context: context)
            return click.0 == .low && click.1.isEmpty && isHarmlessControl(target)
        }
        return true
    }

    /// What Windows does by itself, by the rule of the key that does the same on the Mac: hiding and minimizing are common shortcuts there, filling
    /// the screen is one that can be taken back, and arranging windows is for whoever asks from near the computer. The others ask, as they do there.
    private static func isHarmless(_ command: WindowsCommand, _ target: TargetContext, _ speaker: RequestSpeaker) -> Bool {
        switch command {
        case .printScreen, .showDesktop, .startMenu, .hideApp, .minimizeWindow, .maximizeWindow: target.sensitiveFlows.isSubset(of: [.messaging])
        case .windowLeft, .windowRight, .allWindows, .desktopLeft, .desktopRight: [.person, .caller, .anyone].contains(speaker)
        case .searchWindows, .captureArea, .emojiPanel, .lockScreen: false
        }
    }

    /// The start and the end of a text, a list or a page: Home and End with Cmd or Control go where those keys alone go.
    private static func goesToAnEnd(_ combo: KeyCombo) -> Bool {
        ["home", "end"].contains(combo.key) && [[.command], [.control]].contains(combo.modifiers)
    }

    /// Reload, save (also "save as", which only opens a panel), print (a panel too), full screen, and moving or selecting by word or
    /// paragraph. A reload that would lose what was typed carries its own reason.
    private static func isReversibleShortcut(_ combo: KeyCombo) -> Bool {
        let modifiers = combo.modifiers.subtracting([.shift])
        if modifiers == [.command] { return ["r", "s", "p"].contains(combo.key) }
        if modifiers == [.control, .command] { return combo.key == "f" }
        return modifiers == [.option] && ["up", "down", "left", "right"].contains(combo.key)
    }

    /// The Finder's Go menu: these keys only show a folder, and mean something else in any other application. "Connect to
    /// Server" is not one of them.
    private static func opensAFolder(_ combo: KeyCombo, in app: AppRef?) -> Bool {
        guard app?.bundleID?.lowercased() == "com.apple.finder" else { return false }
        return combo.modifiers == [.command, .option] && combo.key == "l"
            || combo.modifiers == [.command, .shift] && goMenuKeys.contains(combo.key)
    }

    /// Applications, computer, desktop, recents, "go to folder", home, iCloud Drive, network, library, documents, AirDrop, shared
    /// and utilities, in the order of their keys.
    private static let goMenuKeys: Set<String> = ["a", "c", "d", "f", "g", "h", "i", "k", "l", "o", "r", "s", "u"]

    /// Return on an item of the Finder lets its name be written, and F2 in the Explorer (`KeyCombo.meaning`), where Enter opens it. A dialog over the list takes the key for its own button, and in
    /// the window that connects to a server Return connects.
    private static func startsRenaming(_ combo: KeyCombo, _ target: TargetContext) -> Bool {
        guard combo.key == "return", combo.modifiers.isEmpty, KnownApplications.isFileManager(target.app?.bundleID),
              !KnownApplications.isExplorer(target.app?.bundleID) || target.pressed?.key == "f2",
              target.sensitiveFlows.isEmpty, target.dialogText == nil, !target.isInsideNotice, let role = target.element?.role else { return false }
        let window = SafetyTextAnalysis.normalized(target.windowTitle ?? "")
        return [.list, .row, .cell, .image].contains(role) && !["servidor", "server"].contains(where: window.contains)
    }

    /// In the Finder, another of the selected item beside it: "duplica esse arquivo", "make a copy".
    private static func duplicatesAsAsked(_ combo: KeyCombo, _ target: TargetContext, _ requestText: String?) -> Bool {
        combo.key == "d" && combo.modifiers == [.command] && target.app?.bundleID?.lowercased() == "com.apple.finder" && target.dialogText == nil
            && !target.isInsideNotice && RequestIntent(requestText).acts.contains(.copy)
    }

    /// Tiling a window, filling the screen with it and putting it back as it was, all the windows at once, and the next desktop. macOS takes
    /// these keys before any application does.
    private static func arrangesWindows(_ combo: KeyCombo) -> Bool {
        let isArrow = ["up", "down", "left", "right"].contains(combo.key)
        switch combo.modifiers {
        case [.control], [.control, .function, .shift], [.control, .function, .shift, .option]: return isArrow
        case [.control, .function]: return isArrow || ["f", "c", "r"].contains(combo.key)
        default: return false
        }
    }

    /// The Finder's view options and quick look, the pane of the Explorer that shows what is in a file, and a browser's favourite, which its own panel takes back, and the list of them. A
    /// dialog may take the same key for one of its buttons: there Cmd+D is "Don't Save".
    private static func onlyShows(_ combo: KeyCombo, _ target: TargetContext) -> Bool {
        guard target.element != nil, target.dialogText == nil, !target.isInsideNotice, target.sensitiveFlows.isSubset(of: [.messaging]) else { return false }
        if target.app?.bundleID?.lowercased() == "com.apple.finder" { return combo.modifiers == [.command] && ["j", "y"].contains(combo.key) }
        if KnownApplications.isExplorer(target.app?.bundleID) { return combo.modifiers == [.command] && combo.key == "y" }
        return KnownApplications.isBrowser(target.app?.bundleID)
            && (combo.modifiers == [.command] && combo.key == "d" || combo.modifiers == [.command, .option] && combo.key == "b")
    }

    /// A style, a list or a side for the text, by the application that says so in its own list of keys: in Mail the same ones answer
    /// everybody. In a document that fills a page, the ones that web editors share.
    private static func changesTheLook(_ combo: KeyCombo, _ target: TargetContext) -> Bool {
        let app = target.app?.bundleID?.lowercased()
        switch combo.modifiers {
        case [.command, .shift]:
            if app == "com.apple.notes" { return ["t", "h", "j", "b", "m", "l", "u", "7", "8", "9"].contains(combo.key) }
            return app == "com.microsoft.word" && combo.key == "l" || target.surroundings.isInADocument && DocumentPage.stylingKeys.contains(combo.key)
        case [.command]: return app == "com.microsoft.word" && ["l", "e", "r", "j"].contains(combo.key)
        default: return false
        }
    }

    private static let navigationKeys: Set<String> = [
        "up", "down", "left", "right", "page-up", "page-down", "home", "end", "tab", "escape",
    ]
    private static let textRoles: Set<ElementRole> = [.textField, .textArea, .comboBox]
}
