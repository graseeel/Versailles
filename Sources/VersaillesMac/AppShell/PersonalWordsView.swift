import SwiftUI
import VersaillesRuntime

/// Settings › Voice: the words the recognizer gets wrong, as chips beside the field that adds them.
struct PersonalWordsView: View {
    private enum Field: Hashable { case draft, chips }

    @State private var editor: PersonalWordsEditor
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private let copy: PersonalWordsCopy
    private let scene: SetupPresentation?
    private let voice: SpeechEngineOption?

    /// `voice`: the one chosen, nil when there is none.
    init(editor: PersonalWordsEditor = PersonalWordsEditor(), scene: SetupPresentation? = nil,
         voice: SpeechEngineOption? = .parakeetLocal,
         preferredLanguages: [String] = Locale.preferredLanguages) {
        _editor = State(initialValue: editor)
        self.scene = scene
        self.voice = voice
        copy = PersonalWordsCopy(preferredLanguages: preferredLanguages)
    }

    private var spring: Animation? { reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(copy.title, systemImage: "character.cursor.ibeam")
                .labelStyle(DobraLabel()).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                detail(copy.detail)
                if let notice = copy.notice(voice: voice) { SetupWarning(message: notice) }
                field
                if editor.isFull {
                    detail(copy.full(refused: editor.refusal?.count ?? 0))
                } else if let refusal = editor.refusal {
                    SetupWarning(message: copy.message(refusal))
                }
                if !editor.list.isEmpty { chips }
                if editor.hasMore {
                    Button(editor.showsAll ? copy.showLess : copy.showAll(editor.list.words.count)) {
                        withAnimation(spring) { editor.showsAll.toggle() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dobraSurface()
        }
        .onChange(of: editor.draft) {
            if editor.draftHasSeparator { add() }
            // `editor.draft`: adding may have just emptied it.
            holdEscape(!editor.draft.isEmpty)
        }
        .onChange(of: focus) { previous, current in
            if previous == .draft { add() }
            if current == .chips { editor.selectSomething() }
        }
        .onDisappear {
            holdEscape(false)
            editor.add()
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.primary.opacity(0.76))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Field

    private var field: some View {
        HStack(spacing: 8) {
            TextField(copy.title, text: $editor.draft,
                      prompt: Text(copy.placeholder(isEmpty: editor.list.isEmpty, isFull: editor.isFull))
                          // A color of its own: the prompt ignores opacity, and looked like text already written.
                          .foregroundStyle(Color(dobra: scheme == .dark ? 0x9c9ca3 : 0x66666c)))
                .autocorrectionDisabled()
                .focused($focus, equals: .draft)
                .onSubmit(add)
                // Only a new press: holding Backspace to erase the text must not go on into the list.
                .onKeyPress(phases: .down) { press in
                    guard press.key.isBackspace, editor.draft.isEmpty else { return .ignored }
                    removed(withAnimation(spring) { editor.removeNewest() })
                    return .handled
                }
                .accessibilityHint(editor.refusal.map(copy.message) ?? "")
            Button(copy.add, action: add)
                .disabled(editor.draft.allSatisfy(\.isWhitespace))
        }
        .disabled(editor.isFull)
    }

    private func add() {
        let outcome = withAnimation(spring) { editor.add() }
        if let text = copy.announcement(outcome) { AccessibilityNotification.Announcement(text).post() }
        if editor.isFull, focus == .draft { focus = .chips }
    }

    private func holdEscape(_ hold: Bool) {
        scene?.clearDraft = hold ? { editor.draft = "" } : nil
    }

    // MARK: Chips

    /// One stop for Tab, with the arrows inside: a hundred words are not a hundred stops.
    private var chips: some View {
        ChipFlow(spacing: 6) {
            ForEach(editor.shown, id: \.self) { word in
                WordChip(word: word, copy: copy, selected: focus == .chips && editor.selected == word,
                         lit: editor.repeated.contains(word)) { remove(word) }
                    .onTapGesture {
                        editor.select(word)
                        focus = .chips
                    }
                    .transition(reduced ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .focusable(interactions: .edit).focused($focus, equals: .chips).focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .onKeyPress(phases: .down) { press in
            guard press.key.isBackspace || press.key == .deleteForward else { return .ignored }
            removed(withAnimation(spring) { editor.removeSelected() })
            return .handled
        }
        .accessibilityElement(children: .contain).accessibilityLabel(copy.title)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        editor.moveSelection(step)
        return .handled
    }

    private func remove(_ word: String) {
        withAnimation(spring) { editor.remove(word) }
        removed(word)
    }

    private func removed(_ word: String?) {
        guard let word else { return }
        AccessibilityNotification.Announcement(copy.removed(word)).post()
        if editor.list.isEmpty, focus == .chips { focus = .draft }
    }
}

private extension KeyEquivalent {
    /// The Backspace key sends U+007F, and `.delete` is U+0008.
    var isBackspace: Bool { self == .delete || character == "\u{7F}" }
}

/// No system glass here: a hundred of them would weigh on the scrolling. The light is a still gradient.
private struct WordChip: View {
    let word: String
    let copy: PersonalWordsCopy
    let selected: Bool
    let lit: Bool
    let remove: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 2) {
            Text(verbatim: word).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.primary.opacity(hovered || contrast == .increased ? 0.9 : 0.6))
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false).help(copy.remove)
        }
        .padding(.leading, 12).padding(.trailing, 3).frame(height: 28)
        .background { glass }
        .contentShape(Capsule())
        .onHover { hovered = $0 }
        .help(word.count > 40 ? word : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.chip(word))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, remove)
        .accessibilityAction(named: copy.remove, remove)
    }

    private var glass: some View {
        let dark = scheme == .dark, marked = selected || lit
        let edge = marked ? Color.setupAccent : .primary.opacity(contrast == .increased ? 0.6 : 0.13)
        let shape = Capsule(style: .circular)
        return shape
            .fill(LinearGradient(colors: [.white.opacity(dark ? 0.15 : 0.95), .white.opacity(dark ? 0.06 : 0.55)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(shape.fill(Color.setupAccent.opacity(marked ? 0.16 : hovered ? 0.06 : 0)))
            .overlay(shape.strokeBorder(edge, lineWidth: selected ? 2 : 1))
    }
}

/// Lines that wrap, each view at its own size and never wider than the line.
private struct ChipFlow: Layout {
    let spacing: CGFloat

    func makeCache(subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let frames = frames(cache, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        for (subview, frame) in zip(subviews, frames(cache, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ sizes: [CGSize], width: CGFloat) -> [CGRect] {
        var origin = CGPoint.zero, line: CGFloat = 0
        return sizes.map { size in
            let fitted = CGSize(width: min(size.width, width), height: size.height)
            if origin.x > 0, origin.x + fitted.width > width {
                origin = CGPoint(x: 0, y: origin.y + line + spacing)
                line = 0
            }
            defer {
                origin.x += fitted.width + spacing
                line = max(line, fitted.height)
            }
            return CGRect(origin: origin, size: fitted)
        }
    }
}
