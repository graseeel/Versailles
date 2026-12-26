import Testing
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite("The pill of the open window", .timeLimit(.minutes(1)))
@MainActor
struct OpenWindowPillTests {
    private let status = WakeStatusModel(), shown = Locked<[OpenWindowPill.Shown?]>([]), read = Locked<CheckedContinuation<Void, Never>?>(nil)
    private let start = ContinuousClock.now, pill: OpenWindowPill

    init() {
        pill = OpenWindowPill(status: status, name: { "Versailles" }, now: { [start] in start + .milliseconds(200) },
                              sleep: { [read] _ in await withCheckedContinuation { wake in read.update { $0 = wake } } },
                              show: { [shown] now in shown.update { $0.append(now) } })
    }

    private var face: OpenWindowHearing.Face? { shown.value.last??.face }

    @Test("it opens with all its time, writes what is being said, and leaves with the window")
    func wordsAsTheyCome() async {
        pill.windowChanged(until: start + .seconds(20), total: 20)
        #expect(shown.value == [.init(remaining: 20, total: 20, face: .ready)])
        status.hearing = .words("abre a")
        await waitWhile { face != .words("abre a") }
        status.hearing = .words("abre a calculadora")
        await waitWhile { face != .words("abre a calculadora") }
        status.hearing = .quiet
        await waitWhile { face != .ready }
        pill.windowChanged(until: nil, total: 20)
        #expect(shown.value.last == .some(nil))
        // Heard after it, which is nobody's.
        let count = shown.value.count
        status.hearing = .words("e depois")
        await Task.yield()
        pill.windowChanged(until: start + .seconds(40), total: 20)
        await waitWhile { shown.value.count == count }
        #expect(shown.value[count]?.remaining == 20 && !shown.value.dropFirst(count).contains(nil))
    }

    @Test("what was no request says so for as long as it takes to read")
    func theReason() async {
        pill.windowChanged(until: start + .seconds(20), total: 20)
        status.hearing = .setAside("bom dia Joana", .soundPlaying)
        await waitWhile { read.value == nil }
        guard case .explanation(let line)? = face else { Issue.record("no reason was given"); return }
        #expect(line.contains("Versailles"))
        read.update { $0.take() }?.resume()
        await waitWhile { face != .ready }
        #expect(face == .ready)
    }
}
