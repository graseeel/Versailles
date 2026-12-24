import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
import VersaillesCore
@testable import VersaillesMac

/// The last details of the pill: how it leaves, what shows between two states, and what a notice needs.
@Suite("Dobra pill finish")
@MainActor
struct PillFinishTests {
    /// Every instant of a motion, one per frame at 120 Hz.
    private func frames(_ motion: DobraMotion, from now: Double) -> [(at: Double, frame: DobraMotion.Frame)] {
        stride(from: now, to: motion.start + motion.duration, by: 1 / 120).map { ($0, motion.frame(at: $0)) }
    }

    // MARK: White light of the drop

    @Test func theLightAtTheBaseIsGoneBeforeTheDropIs() {
        #expect(GlassDrop.glow(bottom: 80) == 1)
        #expect(GlassDrop.glow(bottom: 16) == 0)
        // The last sliver, as `GlassDrop` draws it at the instant the way up ends.
        let sliver = GlassDrop.outline(center: CGPoint(x: 90, y: -23), radius: 18, neck: 35)
        #expect(sliver.boundingRect.maxY > 0 && GlassDrop.glow(bottom: sliver.boundingRect.maxY) == 0)
    }

    /// Drawn: the drop on its way out never has white over a good part of it.
    @Test(arguments: [0.0, 0.03, 0.06, 0.09, 0.12])
    func theLastFramesAreNotAWhiteSliver(time: Double) throws {
        let view = GlassDrop(time: time, theme: .dark).environment(\.pillReduceTransparencyOverride, true).background(.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        var glass = 0, white = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let least = min(color.redComponent, color.greenComponent, color.blueComponent)
                if color.blueComponent > 0.12 { glass += 1 }
                if least > 0.75 { white += 1 }
            }
        }
        #expect(glass > 0)
        #expect(Double(white) < 0.08 * Double(glass), "\(white) of \(glass) at \(time)")
    }

    // MARK: Words on the way out

    @Test func theWordsAreGoneBeforeTheCapsuleShrinksOverThem() {
        let shown = DobraMotion(start: 0, fromWidth: 350, toWidth: 350, opening: false, closing: false, reduced: false)
        let closing = DobraMotion.transition(from: shown, at: 5, width: 350, closing: true, reduced: false)
        #expect(closing.contentWidth == 350)
        for (at, frame) in frames(closing, from: 5) where frame.contentOpacity > 0.1 {
            #expect(frame.width > 350 * 0.9, "\(frame.width) at \(at - 5) with the words at \(frame.contentOpacity)")
        }
        #expect(closing.frame(at: 5.1).contentOpacity == 0)
        #expect(closing.frame(at: 5.3).width < 70)
    }

    /// 21 and 22/12/2026: a pill closed 0.3 s after it opened showed "O…", and words that had only begun to appear
    /// jumped to full before they left.
    @Test(arguments: [0.1, 0.3, 0.45, 0.5, 0.55, 0.62, 0.8])
    func closingWhileOpeningGoesOnFromWhatIsShown(cut: Double) {
        let opening = DobraMotion.transition(from: nil, at: 0, width: 230, closing: false, reduced: false)
        let before = opening.frame(at: cut)
        let closing = DobraMotion.transition(from: opening, at: cut, width: 230, closing: true, reduced: false)
        let after = closing.frame(at: cut)
        #expect(abs(after.contentOpacity - before.contentOpacity) < 0.001)
        #expect(closing.contentWidth == 230, "the words keep the layout they had")
        #expect(before.dropTime != nil || abs(after.width - before.width) < 0.5)
        let opacities = frames(closing, from: cut).map(\.frame.contentOpacity)
        #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0 >= $1 }, "words never come back while closing")
    }

    @Test func anAnswerShrinksOnlyAfterItsWordsFade() {
        let answer = AnswerPresentation(from: .thinking, size: CGSize(width: 190, height: 56), fadesIn: false, reduced: false, at: 0)
        answer.write(String(repeating: "Uma resposta de várias linhas. ", count: 8), isComplete: true, at: 0)
        let size = answer.targetSize
        _ = answer.leave(at: 5)
        #expect(abs(answer.frame(at: 5.05).height - size.height) < 0.5)
        #expect(answer.frame(at: 5.1).textOpacity == 0)
        #expect(answer.frame(at: 5.26).height < 57)
    }

    // MARK: One state after another

    /// A local command: "Pensando" for 0.1 to 0.4 s, then the action. The pill used to vanish and fall again as a drop.
    @Test(arguments: [0.05, 0.1, 0.3, 0.45])
    func aShortThinkingTurnsIntoTheActionInPlace(cut: Double) {
        let thinking = DobraMotion.transition(from: nil, at: 0, width: 190, closing: false, reduced: false, inPlace: true)
        #expect(thinking.frame(at: cut).dropTime == nil)
        let acting = DobraMotion.transition(from: thinking, at: cut, width: 350, closing: false, reduced: false)
        #expect(!acting.opening)
        #expect(abs(acting.frame(at: cut).width - 190) < 0.001)
        #expect(abs(acting.frame(at: cut).opacity - thinking.frame(at: cut).opacity) < 0.001)
        #expect(frames(acting, from: cut).allSatisfy { $0.frame.dropTime == nil && $0.frame.width >= 189 })
        #expect(acting.frame(at: cut + 0.4).opacity == 1)
    }

    @Test func aDropOnScreenIsNeverSwappedForAFade() {
        let listening = DobraMotion.transition(from: nil, at: 0, width: 230, closing: false, reduced: false)
        let thinking = DobraMotion.transition(from: listening, at: 0.2, width: 190, closing: false, reduced: false, inPlace: true)
        #expect(!thinking.inPlace)
        #expect(thinking.frame(at: 0.2).dropTime == listening.frame(at: 0.2).dropTime)
    }

    // MARK: Notice

    /// The notice of `HeardVoice.hintOverSound`, with the wave's place given to it: whole, in both languages.
    @Test(arguments: ["Com som tocando, diga Versailles antes", "While sound is playing, say Versailles first"])
    func theSoundHintFitsTheLine(hint: String) {
        // The open pill: padding, mark, close button and the spaces between.
        let line: CGFloat = InvocationPanel.width - 28 - 32 - 12 - 12 - 28
        #expect(LiveWordsLayout.noteWidth(hint) * 0.8 <= line)
        #expect(LiveWordsLayout.noteWidth("Com som tocando, diga Versailles antes") <= line, "at its full size in Portuguese")
    }

    /// The line that asks for the request again, whole and in one line, in both languages.
    @Test(arguments: ["pt-BR", "en-US"])
    func theLineThatAsksAgainFits(language: String) {
        let line: CGFloat = InvocationPanel.width - 28 - 32 - 12 - 12 - 28
        let note = MentionPanelStrings.sayItAgain(preferredLanguages: [language])
        #expect(!LiveWordsLayout.noteNeedsLines(note, width: line))
    }

    /// Why nothing was done, said in an open conversation: longer than the line, it takes up to three and is not cut.
    @Test(arguments: [["pt-BR"], ["en-US"]])
    func aLongNoticeTakesMoreLines(languages: [String]) {
        let line: CGFloat = InvocationPanel.width - 28 - 32 - 12 - 12 - 28
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        for notice in [
            SpokenMessages.nothingOpenByThatName("zebra", said: "Fecha o Zebra?", preferredLanguages: languages),
            SpokenMessages.requestNotUnderstood(heard: String(repeating: "palavra ", count: 30), preferredLanguages: languages),
        ] {
            #expect(LiveWordsLayout.noteNeedsLines(notice, width: line), "\(notice)")
            let box = (notice as NSString).boundingRect(
                with: NSSize(width: line, height: .infinity), options: .usesLineFragmentOrigin, attributes: [.font: font])
            #expect(box.height <= 50, "\(notice)")
        }
        #expect(!LiveWordsLayout.noteNeedsLines(HeldAnswer.speakNow, width: line))
    }
}
