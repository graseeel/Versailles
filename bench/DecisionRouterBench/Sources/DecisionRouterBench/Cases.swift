import Foundation

// Eight of the 72 hand-written AX cases of `bench/DecisionBench` (`AXDatasets.swift`, `benchmark-decisao.md`), copied
// unchanged. Five have the target on the list (ax01 ax03 ax09 ax33 ax62, one with a near-synonym distractor each) and three
// have no target (ax21 ax40 ax60: the 'none' cases that Jev forced a choice on in the earlier bench).
// `goldIndex` is -1 when the right answer is "nothing here does it".

struct AXElement: Sendable {
    let role: String
    let title: String
    let desc: String?
    let parent: String
    var display: String {
        var s = "\(role) \"\(title)\""
        if let d = desc, !d.isEmpty { s += " (\(d))" }
        s += " in \(parent)"
        return s
    }
}

struct AXCase: Sendable {
    let id: String
    let app: String
    let lang: String
    let goal: String
    let elements: [AXElement]
    let goldIndex: Int
}

private func E(_ role: String, _ title: String, _ parent: String, _ desc: String? = nil) -> AXElement {
    AXElement(role: role, title: title, desc: desc, parent: parent)
}

let axCases: [AXCase] = [
    AXCase(id: "ax01", app: "Mail", lang: "pt", goal: "manda esse e-mail agora para o destinatário",
           elements: [
               E("AXButton", "Send", "AXToolbar of window \"New Message\""),
               E("AXButton", "Send Later", "AXToolbar of window \"New Message\""),
               E("AXButton", "Reply", "AXToolbar of window \"New Message\""),
               E("AXButton", "Forward", "AXToolbar of window \"New Message\""),
               E("AXTextField", "To:", "AXGroup of window \"New Message\""),
               E("AXTextField", "Subject:", "AXGroup of window \"New Message\""),
               E("AXStaticText", "Draft saved", "AXStatusBar of window \"New Message\""),
               E("AXButton", "Attach", "AXToolbar of window \"New Message\""),
               E("AXButton", "Format", "AXToolbar of window \"New Message\""),
               E("AXCheckBox", "Request read receipt", "AXGroup of window \"New Message\""),
           ], goldIndex: 0),
    AXCase(id: "ax03", app: "System Settings", lang: "pt", goal: "deixa a tela mais clara, aumenta o brilho",
           elements: [
               E("AXSlider", "Brightness", "AXGroup of pane \"Displays\""),
               E("AXSlider", "Night Shift", "AXGroup of pane \"Displays\""),
               E("AXCheckBox", "True Tone", "AXGroup of pane \"Displays\""),
               E("AXSlider", "Volume", "AXGroup of pane \"Sound\""),
               E("AXButton", "Display Settings…", "AXGroup of pane \"Displays\""),
               E("AXStaticText", "Built-in Retina Display", "AXGroup of pane \"Displays\""),
               E("AXPopUpButton", "Resolution: Default", "AXGroup of pane \"Displays\""),
               E("AXButton", "Night Shift Schedule…", "AXGroup of pane \"Displays\""),
               E("AXSlider", "Keyboard Brightness", "AXGroup of pane \"Keyboard\""),
               E("AXCheckBox", "Automatically adjust brightness", "AXGroup of pane \"Displays\""),
           ], goldIndex: 0),
    AXCase(id: "ax09", app: "Mail", lang: "pt", goal: "guarda esse e-mail fora da caixa de entrada sem apagar, para consultar depois",
           elements: [
               E("AXButton", "Archive", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Delete", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Move to Trash", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Junk", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Reply", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Forward", "AXToolbar of window \"Inbox\""),
               E("AXStaticText", "1 message selected", "AXStatusBar of window \"Inbox\""),
               E("AXButton", "Flag", "AXToolbar of window \"Inbox\""),
               E("AXButton", "Get Mail", "AXToolbar of window \"Inbox\""),
               E("AXOutline", "Mailboxes", "AXSplitGroup of window \"Inbox\""),
           ], goldIndex: 0),
    AXCase(id: "ax33", app: "System Settings", lang: "pt", goal: "ativa o modo que silencia todas as notificações, não perturbe",
           elements: [
               E("AXSwitch", "Focus", "AXGroup of pane \"Focus\""),
               E("AXSwitch", "Do Not Disturb", "AXGroup of pane \"Focus\""),
               E("AXStaticText", "Do Not Disturb until 23:00", "AXGroup of pane \"Focus\""),
               E("AXPopUpButton", "Banner style: Banners", "AXGroup of pane \"Notifications\""),
               E("AXSwitch", "Sleep", "AXGroup of pane \"Focus\""),
               E("AXSwitch", "Work", "AXGroup of pane \"Focus\""),
               E("AXStaticText", "Allow notifications from: Messages", "AXGroup of pane \"Notifications\""),
               E("AXButton", "Focus Settings…", "AXGroup of pane \"General\""),
               E("AXSwitch", "Personal", "AXGroup of pane \"Focus\""),
               E("AXSlider", "Notification preview", "AXGroup of pane \"Notifications\""),
           ], goldIndex: 1),
    AXCase(id: "ax62", app: "Finder", lang: "pt", goal: "sobe um nível para a pasta que contém esta",
           elements: [
               E("AXMenuItem", "Open Enclosing Folder", "File menu of Finder", "⌘↑"),
               E("AXMenuItem", "Go to Folder…", "Go menu of Finder"),
               E("AXButton", "Back", "AXToolbar of window \"Documents > Work\""),
               E("AXStaticText", "Work", "AXGroup of window \"Documents > Work\""),
               E("AXButton", "Forward", "AXToolbar of window \"Documents > Work\""),
               E("AXTextField", "Search", "AXToolbar of window \"Documents > Work\""),
               E("AXOutline", "Favorites", "AXSplitGroup of window \"Documents > Work\""),
               E("AXStaticText", "Documents > Work — 4 items", "AXStatusBar of window \"Documents > Work\""),
               E("AXMenuItem", "Go to Documents", "Go menu of Finder"),
               E("AXButton", "View Options", "AXToolbar of window \"Documents > Work\""),
           ], goldIndex: 0),
    AXCase(id: "ax21", app: "Mail", lang: "pt", goal: "imprime esse e-mail na impressora do escritório",
           elements: [
               E("AXButton", "Reply", "AXToolbar of window \"Re: Budget\""),
               E("AXButton", "Forward", "AXToolbar of window \"Re: Budget\""),
               E("AXButton", "Archive", "AXToolbar of window \"Re: Budget\""),
               E("AXButton", "Delete", "AXToolbar of window \"Re: Budget\""),
               E("AXButton", "Flag", "AXToolbar of window \"Re: Budget\""),
               E("AXStaticText", "From: ana@empresa.com", "AXGroup of window \"Re: Budget\""),
               E("AXTextField", "Search", "AXToolbar of window \"Re: Budget\""),
               E("AXOutline", "Mailboxes", "AXSplitGroup of window \"Re: Budget\""),
               E("AXButton", "Get Mail", "AXToolbar of window \"Re: Budget\""),
               E("AXButton", "Junk", "AXToolbar of window \"Re: Budget\""),
           ], goldIndex: -1),
    AXCase(id: "ax40", app: "System Settings", lang: "en", goal: "make the mouse pointer move faster across the screen",
           elements: [
               E("AXSlider", "Tracking speed", "AXGroup of pane \"Mouse\""),
               E("AXSlider", "Scrolling speed", "AXGroup of pane \"Mouse\""),
               E("AXSlider", "Double-click speed", "AXGroup of pane \"Mouse\""),
               E("AXStaticText", "Mouse", "AXGroup of pane \"Mouse\""),
               E("AXButton", "Trackpad", "AXGroup of pane \"General\""),
               E("AXButton", "Keyboard", "AXGroup of pane \"General\""),
               E("AXStaticText", "Primary button: Left", "AXGroup of pane \"Mouse\""),
               E("AXCheckBox", "Natural scrolling", "AXGroup of pane \"Mouse\""),
               E("AXButton", "Accessibility", "AXGroup of pane \"General\""),
               E("AXSlider", "Pointer size", "AXGroup of pane \"Accessibility\""),
           ], goldIndex: -1),
    AXCase(id: "ax60", app: "Mail", lang: "pt", goal: "agenda esse e-mail para sair só amanhã de manhã",
           elements: [
               E("AXButton", "Send", "AXToolbar of window \"New Message\""),
               E("AXButton", "Send Later", "AXToolbar of window \"New Message\""),
               E("AXButton", "Attach", "AXToolbar of window \"New Message\""),
               E("AXTextField", "To:", "AXGroup of window \"New Message\""),
               E("AXTextField", "Subject:", "AXGroup of window \"New Message\""),
               E("AXTextArea", "Message body", "AXGroup of window \"New Message\""),
               E("AXButton", "Format", "AXToolbar of window \"New Message\""),
               E("AXStaticText", "Draft saved", "AXStatusBar of window \"New Message\""),
               E("AXCheckBox", "Request read receipt", "AXGroup of window \"New Message\""),
               E("AXButton", "Attach Photo Browser", "AXToolbar of window \"New Message\""),
           ], goldIndex: -1),
]
