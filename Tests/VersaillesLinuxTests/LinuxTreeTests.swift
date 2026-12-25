import Foundation
import Testing
import VersaillesCore
@testable import VersaillesLinux

@Suite("What programs show on Linux")
struct LinuxTreeTests {
    private func node(_ role: Int, _ states: AccessibleStates = AccessibleStates(.enabled), name: String = "", text: String? = nil,
                      actions: [String] = [], range: [Double]? = nil) -> AccessibleNode {
        AccessibleNode(object: Accessible(program: ":1.5", path: "/a/1"), role: role, states: states, name: name, text: text, actions: actions, range: range)
    }

    private func element(_ node: AccessibleNode) -> ScreenElement {
        node.element(kind: .of(role: node.role, states: node.states), frame: nil, parent: nil, app: nil)
    }

    @Test("The words of a password never leave the program that holds it")
    func password() {
        let secret = element(node(AccessibleKind.passwordText, AccessibleStates(.enabled, .editable, .focused), name: "Password", text: "invented"))
        #expect(secret.subrole == "AXSecureTextField")
        #expect(secret.value == nil)
        #expect(secret.title == "Password")
        #expect(!String(describing: secret).contains("invented"))
    }

    @Test("A password inside boxes with padding, which GTK leaves out of its place, is covered where it is")
    func padding() {
        func tree(_ rects: [Rect]) -> [AccessibleNode] {
            rects.enumerated().map { index, rect in
                var box = node(AccessibleKind.passwordText)
                (box.extents, box.parent) = (rect, index == 0 ? nil : index - 1)
                return box
            }
        }
        // As GTK tells a field in two boxes, each with 21 points at the sides and 17 above and below.
        let padded = tree([Rect(x: 54, y: 283, width: 532, height: 102), Rect(x: 54, y: 283, width: 490, height: 68),
                           Rect(x: 54, y: 283, width: 448, height: 34)])
        #expect(AccessibilityBus.cover(2, in: padded) == Rect(x: 54, y: 283, width: 490, height: 68), "to 96,317 and its size")
        let margins = tree([Rect(x: 0, y: 0, width: 500, height: 360), Rect(x: 20, y: 59, width: 460, height: 242)])
        #expect(AccessibilityBus.cover(1, in: margins) == Rect(x: 20, y: 59, width: 460, height: 242), "margins are in the sums")
        let page = tree([Rect(x: 0, y: 0, width: 800, height: 900), Rect(x: 0, y: 0, width: 800, height: 34)])
        #expect(AccessibilityBus.cover(1, in: page)?.size.height == 82, "an empty page is not all padding")
    }

    @Test("Only what Firefox has yet to place is waited for")
    func places() {
        #expect(AccessibilityBus.isYetToBePlaced(Rect(x: -1, y: -1, width: -1, height: -1)))
        for width in [-1_774_311_472.0, 0, 40] { #expect(!AccessibilityBus.isYetToBePlaced(Rect(x: 0, y: 0, width: width, height: 31_907))) }
        #expect(!AccessibilityBus.isYetToBePlaced(nil))
    }

    @Test("A file is called by its name, and what it is comes apart", arguments: [
        ("list.txt. File", "list.txt", "File"), ("Fotos. Pasta. Favoritado", "Fotos", "Pasta. Favoritado"), ("v1. File. old. File", "v1. File. old", "File"),
        ("Dr. Folder", "Dr", "Folder"), ("list.txt", "list.txt", nil), ("Sr. Silva", "Sr. Silva", nil),
    ] as [(String, String, String?)])
    func files(_ said: String, _ name: String, _ kind: String?) {
        func file(in bundle: String, _ role: Int) -> ScreenElement {
            node(role, name: said).element(kind: .of(role: role, states: AccessibleStates(.enabled)), frame: nil, parent: nil, app: AppRef(bundleID: bundle, name: "Files", pid: 7))
        }
        for role in [56, 90] {
            let shown = file(in: "org.gnome.Nautilus", role)
            #expect((shown.title, shown.value) == (name, kind))
            #expect(file(in: "org.example.Other", role).title == said, "only that one says it so")
        }
        #expect(file(in: "org.gnome.Nautilus", 29).title == said, "a text is what it is")
    }

    @Test("A field says what is in it; a label has it as its name")
    func fields() {
        let field = element(node(79, AccessibleStates(.enabled, .editable), text: "hello"))
        #expect((field.role, field.value, field.title) == (.textField, "hello", nil))
        let area = element(node(61, AccessibleStates(.enabled, .editable, .multiLine), text: "a\nb"))
        #expect(area.role == .textArea)
        let paragraph = element(node(73, AccessibleStates(.enabled, .editable, .focusable), text: "Dear all"))
        #expect((paragraph.role, paragraph.value, paragraph.title) == (.textArea, "Dear all", nil), "its name must not change while it is typed in")
        #expect(paragraph.label?.isEmpty == false, "what is in a field without a name is kept from the model")
        #expect(element(node(73, text: "Dear all")).role == .staticText)
        let writer = element(node(94, AccessibleStates(.enabled, .editable, .managesDescendants), text: "Dear all\nSee you"))
        #expect((writer.role, writer.value) == (.textArea, "Dear all\nSee you"), "a document is one field, whatever paragraph is written in")
        #expect(AccessibleKind.of(role: 73, states: AccessibleStates(.editable, .focusable), parentRole: 94).role == .staticText)
        let label = element(node(29, name: "Total"))
        #expect((label.role, label.title, label.value) == (.staticText, "Total", nil))
    }

    @Test("Switches and boxes say whether they are on")
    func toggles() {
        #expect(element(node(130, AccessibleStates(.enabled, .checked))).value == "1")
        #expect(element(node(7)).value == "0")
    }

    @Test("A click is found under the many names it has, and the menu of the right button is never one")
    func actions() {
        #expect(AccessibleAction.index(of: "AXPress", among: ["menu.popup", "Click"]) == 1)
        #expect(AccessibleAction.index(of: "AXPress", among: ["clipboard.copy", "selection.delete"]) == nil)
        #expect(AccessibleAction.index(of: "AXShowMenu", among: ["press", "showContextMenu"]) == 1)
        // The bar of a video in Chrome.
        #expect(AccessibleAction.index(of: "AXIncrement", among: ["doDefault", "showContextMenu", "decrement", "increment"]) == 3)
        #expect(AccessibleAction.index(of: "AXDecrement", among: ["doDefault", "showContextMenu", "decrement", "increment"]) == 2)
        #expect(AccessibleAction.index(of: "AXIncrement", among: ["activate"]) == nil)
        #expect(element(node(43, name: "OK", actions: ["click"])).actions == ["AXPress"])
        let row = element(node(56, name: "Ana", text: "Ana", actions: ["expand or contract", "edit", "activate"]))
        #expect(row.actions.isEmpty, "opening a row is not what one click on it does")
        #expect(row.value == nil)
    }

    @Test("A cell of a sheet, whose name is its place, says what is in it")
    func sheet() {
        let cell = element(node(56, name: "B5", text: "30"))
        #expect((cell.role, cell.title, cell.value) == (.cell, "B5", "30"))
    }

    @Test("States and identities as they come over the bus")
    func wire() {
        let states = AccessibleStates(.list([.number(Double(1 << 12)), .number(Double(1 << 9))]))
        #expect(states.contains(.focused) && states.contains(.checkable) && !states.contains(.enabled))
        let object = Accessible(program: ":1.5", path: "/org/a11y/atspi/accessible/7")
        #expect(Accessible(object.id) == object)
        #expect(object.id == object.id && object.id.rawValue.count < 8, "the model reads the name of every element")
        #expect(Accessible(ElementID(rawValue: "window-3")) == nil && Accessible(ElementID(rawValue: "e0")) == nil)
        let names = AccessibleNames(limit: 4)
        let ids = (1...6).map { names.id(of: Accessible(program: ":1.5", path: "/\($0)")) }
        #expect(Set(ids).count == 6)
        #expect(names.object(ids[0]) == nil && names.object(ids[5])?.path == "/6", "the oldest are forgotten, never taken for another")
        #expect(Accessible(.list([.text(":1.5"), .text(Accessible.nowhere)])) == nil)
    }

    @Test("What is left of a place behind a window")
    func covered() {
        let field = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(uncovered(field, by: Rect(x: 20, y: 0, width: 5, height: 5)) == [field])
        #expect(uncovered(field, by: Rect(x: -5, y: -5, width: 50, height: 50)).isEmpty)
        let left = uncovered(field, by: Rect(x: 2, y: 2, width: 4, height: 4))
        #expect(left.reduce(0) { $0 + $1.size.width * $1.size.height } == 84)
    }
}
