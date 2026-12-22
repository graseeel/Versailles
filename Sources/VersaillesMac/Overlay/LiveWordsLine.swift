import AppKit
import SwiftUI

/// Where the words being heard go, on one line. They start at the left; once the line is full the new ones come in at
/// the right and the first ones leave. The line only ever moves to the left: a word the recognizer rewrites shorter
/// leaves its gap to the next one, so what is being read never shakes.
struct LiveWordsLayout: Equatable {
    struct Word: Equatable, Identifiable {
        /// Its place in the sentence: a corrected word keeps it, and changes where it is.
        let id: Int
        var text: String
        var x: CGFloat
    }

    static let fontSize: CGFloat = 16
    static let gap: CGFloat = 4
    /// Enough to fill the line twice; what left it long ago is not drawn.
    private static let kept = 26

    private(set) var words: [Word] = []
    /// How far the line went to the left.
    private(set) var shift: CGFloat = 0
    private var widths: [String: CGFloat] = [:]

    static func font() -> NSFont { .systemFont(ofSize: fontSize, weight: .medium) }

    /// How wide a notice is, at the size it is written in.
    static func noteWidth(_ note: String) -> CGFloat {
        ceil((note as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width)
    }

    /// A notice that would be cut on one line, even written smaller (why nothing was done): it takes more lines.
    static func noteNeedsLines(_ note: String, width: CGFloat) -> Bool { noteWidth(note) * 0.8 > width }

    mutating func hear(_ text: String, width available: CGFloat) {
        let spoken = text.split(whereSeparator: \.isWhitespace).map(String.init)
        // Another sentence, not this one rewritten: the line starts over.
        if spoken.count < words.last.map({ $0.id + 1 }) ?? 0, spoken.first != words.first?.text || spoken.count * 2 < (words.last?.id ?? 0) {
            shift = 0
        }
        var x: CGFloat = 0
        var placed: [Word] = []
        for (index, word) in spoken.enumerated() {
            placed.append(Word(id: index, text: word, x: x))
            x += measure(word) + Self.gap
        }
        let end = max(0, x - Self.gap)
        shift = end <= available ? min(shift, max(0, end - available * 0.4)) : max(shift, end - available)
        words = Array(placed.suffix(Self.kept))
    }

    private mutating func measure(_ word: String) -> CGFloat {
        if let known = widths[word] { return known }
        let width = (word as NSString).size(withAttributes: [.font: Self.font()]).width
        widths[word] = width
        return width
    }
}

/// The words the app is hearing, live, or one short line in their place.
struct LiveWordsLine: View {
    let words: String
    /// Said instead of the words: "Pode falar" before the first one, or what was just done.
    let note: String?
    let width: CGFloat
    let palette: DobraPalette
    let reduced: Bool
    @State private var layout: LiveWordsLayout

    private var isLongNote: Bool { note.map { LiveWordsLayout.noteNeedsLines($0, width: width) } ?? false }

    init(words: String, note: String?, width: CGFloat, palette: DobraPalette, reduced: Bool) {
        self.words = words
        self.note = note
        self.width = width
        self.palette = palette
        self.reduced = reduced
        var layout = LiveWordsLayout()
        layout.hear(words, width: width)
        _layout = State(initialValue: layout)
    }

    /// What was written leaves first: two texts are never one over the other.
    static let oneAfterTheOther = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07)),
                                                           removal: .opacity.animation(.easeOut(duration: 0.08)))

    var body: some View {
        ZStack(alignment: .leading) {
            if let note {
                Text(verbatim: note).font(.system(size: isLongNote ? 13 : LiveWordsLayout.fontSize, weight: .semibold))
                    .lineLimit(isLongNote ? 3 : 1).truncationMode(.tail).minimumScaleFactor(0.8)
                    // Another notice is another text: it fades in as the words do, instead of being swapped.
                    .id(note)
                    .transition(Self.oneAfterTheOther)
            } else {
                ZStack(alignment: .leading) {
                    ForEach(layout.words) { word in
                        Text(verbatim: word.text).font(.system(size: LiveWordsLayout.fontSize, weight: .medium))
                            .contentTransition(.opacity)
                            .fixedSize()
                            .offset(x: word.x - layout.shift)
                            .transition(.opacity)
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipped()
                .mask {
                    LinearGradient(stops: [.init(color: .black.opacity(layout.shift > 0.5 ? 0 : 1), location: 0),
                                           .init(color: .black, location: 0.16)],
                                   startPoint: .leading, endPoint: .trailing)
                }
                .transition(Self.oneAfterTheOther)
            }
        }
        .frame(width: width, height: isLongNote ? 50 : 28, alignment: .leading)
        .foregroundStyle(palette.primaryText)
        .animation(.easeOut(duration: 0.16), value: note)
        .onChange(of: words) { _, words in
            withAnimation(reduced ? .easeOut(duration: 0.12) : .smooth(duration: 0.24)) {
                layout.hear(words, width: width)
            }
        }
        // Read by the recognizer out loud is what the person just said: VoiceOver does not repeat it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note ?? words)
    }
}
