import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("Pill and answer reading times")
struct ReadingTimeTests {
    @Test func answerReadingTimeIsThreeSecondsPlusSixtyMsALetterUpToTwelve() {
        #expect(AnswerReadingTime.total(characters: 0) == .seconds(3))
        #expect(AnswerReadingTime.total(characters: 50) == .seconds(6))
        #expect(AnswerReadingTime.total(characters: 600) == .seconds(12))
        #expect(AnswerReadingTime.courtesy == .milliseconds(1500))
    }

    @Test func pointerStopsAndResumesAnswerReadingTime() {
        let start = ContinuousClock.now
        var time = AnswerReadingTime(characters: 50, now: start)
        time.pause(now: start + .seconds(2))
        #expect(time.remaining(now: start + .seconds(60)) == nil)
        time.resume(now: start + .seconds(60))
        #expect(time.remaining(now: start + .seconds(61)) == .seconds(3))
        time.pause(now: start + .milliseconds(63_900))
        time.resume(now: start + .seconds(70))
        #expect(time.remaining(now: start + .seconds(70)) == AnswerReadingTime.afterPointer)
        time.restart(now: start + .seconds(71))
        #expect(time.remaining(now: start + .seconds(71)) == .seconds(6))
    }

    @Test func courtesyStaysBriefly() {
        let now = ContinuousClock.now
        let courtesy = AnswerReadingTime(lasting: AnswerReadingTime.courtesy, now: now)
        #expect(courtesy.remaining(now: now) == .milliseconds(1500))
    }

    @Test func questionsStayAsLongAsErrorsAndRefusalsStayThreeSeconds() {
        #expect(PillReadingTime.hold(for: .interrupted, detail: "Não posso digitar em campos de senha.") == .seconds(3))
        #expect(PillReadingTime.hold(for: .interrupted, detail: "Qual nota você quer apagar?") == .seconds(6))
        #expect(PillReadingTime.hold(for: .interrupted, detail: "Qual deles?  ") == .seconds(6))
        #expect(PillReadingTime.hold(for: .error, detail: "Confira sua conexão.") == .seconds(6))
        #expect(PillReadingTime.isQuestion(.interrupted, "Qual nota? "))
        #expect(!PillReadingTime.isQuestion(.error, "Qual nota?"))
        #expect(!PillReadingTime.isQuestion(.interrupted, "Não posso."))
        #expect(PillReadingTime.hold(for: .interrupted, detail: nil) == nil)
        #expect(PillReadingTime.hold(for: .interrupted, detail: "   ") == nil)
        #expect(PillReadingTime.hold(for: .thinking, detail: "Pensando") == nil)
        #expect(PillReadingTime.hold(for: .acting, detail: "Abrindo Calculadora") == nil)
    }
}
