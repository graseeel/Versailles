import Foundation
import VersaillesCore
import VersaillesRuntime

/// One object a program shows to assistive technologies: the program's name on their bus, and the object's path in it.
struct Accessible: Hashable, Sendable {
    var program: String
    var path: String

    static let nowhere = "/org/a11y/atspi/null"

    init(program: String, path: String) { (self.program, self.path) = (program, path) }

    /// As the programs refer to each other's objects.
    init?(_ value: BusValue?) {
        guard let program = value?[0]?.text, let path = value?[1]?.text, !program.isEmpty, path != Self.nowhere else { return nil }
        self.init(program: program, path: path)
    }

    private static let names = AccessibleNames()

    init?(_ id: ElementID) {
        guard let object = Self.names.object(id) else { return nil }
        self = object
    }

    /// The same for as long as the object lives.
    var id: ElementID { Self.names.id(of: self) }
}

/// Short names for the objects: the model reads the name of every element, and the path of each would take the room of others.
final class AccessibleNames: @unchecked Sendable {
    private let lock = NSLock(), limit: Int
    private var numbers: [Accessible: Int] = [:], objects: [Int: Accessible] = [:]
    private var last = 0

    /// `limit`: how many are remembered. The oldest half goes at once, and asking for one of those finds nothing.
    init(limit: Int = 50_000) { self.limit = limit }

    func id(of object: Accessible) -> ElementID {
        lock.withLock {
            if let number = numbers[object] { return ElementID(rawValue: "e\(number)") }
            if numbers.count >= limit {
                numbers = numbers.filter { $0.value > last - limit / 2 }
                objects = objects.filter { $0.key > last - limit / 2 }
            }
            last += 1
            (numbers[object], objects[last]) = (last, object)
            return ElementID(rawValue: "e\(last)")
        }
    }

    func object(_ id: ElementID) -> Accessible? {
        guard id.rawValue.hasPrefix("e"), let number = Int(id.rawValue.dropFirst()) else { return nil }
        return lock.withLock { objects[number] }
    }
}

/// The states of AT-SPI that are read, by their place in the set.
enum AccessibleState: Int {
    case active = 1, busy = 3, checked = 4, defunct = 6, editable = 7, enabled = 8, expanded = 10, focusable = 11, focused = 12
    case modal = 16, multiLine = 17, pressed = 20, selected = 23, sensitive = 24, showing = 25, visible = 30
    case managesDescendants = 31, checkable = 41
}

struct AccessibleStates: Sendable, Equatable {
    private var bits: UInt64 = 0

    init(_ value: BusValue?) {
        for (index, word) in (value?.list ?? []).prefix(2).enumerated() { bits |= UInt64(word.number ?? 0) << (32 * index) }
    }

    init(_ states: AccessibleState...) { for state in states { bits |= 1 << state.rawValue } }

    mutating func set(_ state: AccessibleState, _ on: Bool) { bits = on ? bits | 1 << state.rawValue : bits & ~(1 << state.rawValue) }

    func contains(_ state: AccessibleState) -> Bool { bits & (1 << state.rawValue) != 0 }
}

/// What a role of AT-SPI is by the names the rest of the app uses, the Mac's.
struct AccessibleKind: Equatable, Sendable {
    var rawRole: String
    var role: ElementRole
    var subrole: String?

    init(_ rawRole: String, _ role: ElementRole, _ subrole: String? = nil) {
        (self.rawRole, self.role, self.subrole) = (rawRole, role, subrole)
    }

    static let application = 75, frame = 23, window = 69, webDocument = 95, passwordText = 40, menuBar = 34, terminal = 60, cell = 56, document = 94
    /// Roles whose words are only in their text, not in their name.
    static let wordsInText: Set<Int> = [29, 73, 81, 83, 85, 109, 116, 122, 123, 32, 56, 88, 105, 108]
    static let withRange: Set<Int> = [42, 48, 51, 52, 103]

    static func of(role: Int, states: AccessibleStates = AccessibleStates(), isRoot: Bool = false, parentRole: Int? = nil) -> AccessibleKind {
        let isEditable = states.contains(.editable)
        // A part of a page that takes text, or of a table of Writer. As plain words its name would be what is in it, and would
        // change with the first letter typed. What is straight in a document is the text of that one field.
        if isEditable, states.contains(.focusable), [73, 81, 83, 85].contains(role), parentRole != document {
            return AccessibleKind("AXTextArea", .textArea)
        }
        switch role {
        case frame, window, 28: return AccessibleKind("AXWindow", .window)
        // A window of its own, or a box drawn inside a page.
        case 16, 2, 9, 19, 22: return isRoot ? AccessibleKind("AXWindow", .window, "AXDialog") : AccessibleKind("AXGroup", .group, "AXApplicationDialog")
        case webDocument: return AccessibleKind("AXWebArea", .other)
        case passwordText: return AccessibleKind("AXTextField", .textField, "AXSecureTextField")
        case terminal: return AccessibleKind("AXTextArea", .textArea)
        case 61, 76, 77, 79, 82, 94, 96:
            if isEditable { return states.contains(.multiLine) || role == document ? AccessibleKind("AXTextArea", .textArea) : AccessibleKind("AXTextField", .textField) }
            return role == 79 ? AccessibleKind("AXTextField", .textField) : role == 61 ? AccessibleKind("AXStaticText", .staticText)
                : AccessibleKind("AXGroup", .group)
        case 43, 62: return AccessibleKind("AXButton", .button)
        case 129: return AccessibleKind("AXMenuButton", .popUpButton)
        case 7: return AccessibleKind("AXCheckBox", .checkbox)
        case 130: return AccessibleKind("AXCheckBox", .checkbox, "AXSwitch")
        case 44: return AccessibleKind("AXRadioButton", .radio)
        case 37: return AccessibleKind("AXRadioButton", .tab, "AXTabButton")
        case 38: return AccessibleKind("AXTabGroup", .group)
        case 88: return AccessibleKind("AXLink", .link)
        case 8, 35, 45, 59: return AccessibleKind("AXMenuItem", .menuItem)
        // What opens from the bar of the menus is, in the bar, one of its items.
        case 33: return parentRole == menuBar ? AccessibleKind("AXMenuBarItem", .menuItem) : AccessibleKind("AXMenu", .menu)
        case 41: return AccessibleKind("AXMenu", .menu)
        case menuBar: return AccessibleKind("AXMenuBar", .menuBar)
        case 63: return AccessibleKind("AXToolbar", .toolbar)
        case 31, 98, 121: return AccessibleKind("AXList", .list)
        case 65, 66: return AccessibleKind("AXOutline", .list)
        case 55, 92: return AccessibleKind("AXTable", .list)
        case 32, 90, 91: return AccessibleKind("AXRow", .row)
        case 10, 47, 56, 57, 58: return AccessibleKind("AXCell", .cell)
        case 13, 26, 27: return AccessibleKind("AXImage", .image)
        case 1, 29, 73, 81, 116: return AccessibleKind("AXStaticText", .staticText)
        case 83: return AccessibleKind("AXHeading", .staticText)
        case 11: return isEditable ? AccessibleKind("AXComboBox", .comboBox) : AccessibleKind("AXPopUpButton", .popUpButton)
        case 15, 51: return AccessibleKind("AXSlider", .slider)
        case 52: return isEditable ? AccessibleKind("AXTextField", .textField) : AccessibleKind("AXIncrementor", .other)
        case 48: return AccessibleKind("AXScrollBar", .other)
        case 42, 103: return AccessibleKind("AXProgressIndicator", .other)
        case 64: return AccessibleKind("AXHelpTag", .other)
        case 49, 68: return AccessibleKind("AXScrollArea", .scrollArea)
        case 0, 67, 70: return AccessibleKind("AXUnknown", .other)
        default: return AccessibleKind("AXGroup", .group)
        }
    }
}

/// The names programs give to what a click does. GTK also lists the commands of the menu of the right button.
enum AccessibleAction {
    private static let presses: Set<String> = [
        "click", "press", "activate", "jump", "toggle", "check", "uncheck", "select", "open", "dodefault", "push", "switch",
        "default.activate", "expand", "collapse", "follow",
    ]
    private static let menus: Set<String> = ["menu.popup", "showcontextmenu", "show menu", "showmenu", "popup", "context menu"]

    /// The place of the action behind one of the Mac's names, or nil when the element has none.
    static func index(of name: String, among actions: [String]) -> Int? {
        // What GTK 3 offers for the cells of a list opens them, as two clicks do; one click selects.
        if actions.contains("expand or contract") { return nil }
        let wanted: Set<String> = switch name {
        case "AXPress": presses
        case "AXShowMenu": menus
        case "AXIncrement": ["increment"]
        case "AXDecrement": ["decrement"]
        default: []
        }
        return actions.firstIndex { wanted.contains($0.lowercased()) }
    }
}

/// An object as it answered.
struct AccessibleNode: Sendable {
    var object: Accessible
    var role: Int
    var states: AccessibleStates
    var interfaces: Set<String> = []
    /// In its own window.
    var extents: Rect?
    var name = ""
    var description = ""
    var text: String?
    var placeholder: String?
    var actions: [String] = []
    /// Value, minimum and maximum.
    var range: [Double]?
    var parent: Int?
    var depth = 0

    func offers(_ interface: String) -> Bool { interfaces.contains(interface) }
    var isSecret: Bool { role == AccessibleKind.passwordText }

    func element(kind: AccessibleKind, frame: Rect?, parent: ElementID?, app: AppRef?) -> ScreenElement {
        let isToggle = [.checkbox, .radio].contains(kind.role)
        let isField = [.textField, .textArea, .comboBox].contains(kind.role)
        let words = text.map { $0.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var title = !name.isEmpty ? name : isField ? nil : words.flatMap { $0.isEmpty ? nil : $0 }
        var names = [String]()
        if AccessibleAction.index(of: "AXPress", among: actions) != nil { names.append("AXPress") }
        if AccessibleAction.index(of: "AXShowMenu", among: actions) != nil { names.append("AXShowMenu") }
        if range != nil, [.slider, .textField].contains(kind.role) || kind.rawRole == "AXIncrementor" { names += ["AXIncrement", "AXDecrement"] }
        if states.contains(.focusable) { names.append("AXFocus") }
        var value: String? = isSecret ? nil : isToggle ? (states.contains(.checked) ? "1" : "0")
            : isField ? text : role == AccessibleKind.cell && title != words ? words : range.map { String($0[0]) }
        // The file manager of GNOME says what a file is after its name: "list.txt. File", "Photos. Folder. Starred".
        if app?.bundleID?.lowercased() == "org.gnome.nautilus", [.row, .cell].contains(kind.role),
           let said = title?.wholeMatch(of: /(.+)\. ((?:File|Folder|Arquivo|Pasta|Ficheiro)(?:\. .+)?)/) {
            (title, value) = (String(said.1), String(said.2))
        }
        // What is in a field nobody named is not shown to the model.
        let label = title != nil || kind.role != .textArea ? nil : role == AccessibleKind.document ? appText("Documento", "Document")
            : [73, 81, 83].contains(role) ? appText("Parágrafo", "Paragraph") : nil
        var element = ScreenElement(
            id: object.id, role: kind.role, rawRole: kind.rawRole, subrole: kind.subrole, title: title, label: label, value: value,
            placeholder: placeholder, help: description.isEmpty || description == title ? nil : description, frame: frame,
            isEnabled: states.contains(.sensitive) || states.contains(.enabled), isFocused: states.contains(.focused),
            isSelected: states.contains(.selected) || (role == 62 && (states.contains(.pressed) || states.contains(.checked))),
            actions: names, parent: parent, depth: depth, app: app)
        if let range { (element.minValue, element.maxValue) = (range[1], range[2]) }
        return element
    }
}
