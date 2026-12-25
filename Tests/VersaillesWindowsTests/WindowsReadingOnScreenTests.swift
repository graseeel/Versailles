import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

private struct Told: Decodable {
    struct Element: Decodable {
        var id: String
        var name: String
        var role: String
        var value: String?
        var parent: Int?
    }
    var elements: [Element]
}

private func read(_ windows: HWND?..., depth: Int32 = 8, options: Int32 = 0) throws -> [Told.Element] {
    let handles = windows.map { UInt(bitPattern: $0) }
    let text = try #require(versailles_uia_snapshot_for_windows(handles, Int32(handles.count), 200, 0, depth, 0, 1, options))
    defer { versailles_uia_free(text) }
    return try JSONDecoder().decode(Told.self, from: Data(String(cString: text).utf8)).elements
}

@Suite("What is read of windows that are open")
struct WindowsReadingOnScreenTests {
    /// An open menu hangs from the desktop, and only the window was read.
    @Test func whatOpensInAWindowApartIsReadWithTheOneItIsOverAndOnlyOnce() throws {
        let stage = Stage {
            let main = Stage.top("Folha de teste"), apart = Stage.top(accessory: true), tied = Stage.top(accessory: true, owner: main)
            _ = Stage.child("BUTTON", "Guardar", of: main)
            _ = Stage.child("BUTTON", "Propriedades", of: apart)
            _ = Stage.child("BUTTON", "Enviar para", of: tied)
            return [main, apart, tied]
        }
        let (main, apart, tied) = (stage.made[0], stage.made[1], stage.made[2])
        let elements = try read(main, tied, apart)
        #expect(elements.first?.name == "Folha de teste")
        #expect(elements.first?.role == "Window")
        #expect(elements.count { $0.name == "Propriedades" } == 1)
        // Windows ties this one to the window: UI Automation tells it there already.
        #expect(elements.count { $0.name == "Enviar para" } == 1)
        let menu = try #require(elements.firstIndex { $0.name == "Propriedades" }), kept = try #require(elements.firstIndex { $0.name == "Guardar" })
        #expect(menu < kept)
        #expect(elements[menu].parent.flatMap { elements[$0].parent } == 0)
        #expect(try !read(main).contains { $0.name == "Propriedades" })
    }

    /// It ended at 500 bytes, in the middle of a page: "resume isso" had half of a paragraph.
    @Test func aTextIsReadWhole() throws {
        let text = (1...120).map { "Parágrafo \($0): a ação começa amanhã de manhã." }.joined(separator: "\r\n")
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("EDIT", text, of: main, ES_MULTILINE | ES_AUTOVSCROLL)]
        }
        #expect(try read(stage.made[0]).first { $0.role == "Edit" || $0.role == "Document" }?.value == text)
    }

    /// Of one that is past all measure the beginning is read, up to a whole letter.
    @Test func whatIsLeftOutOfALongTextNeverSplitsALetter() throws {
        for (edge, kept) in [("😀", 0), ("a\u{301}", 0), ("bc", 1)] {
            let text = String(repeating: "a", count: 99_999) + edge + "fim"
            let stage = Stage {
                let main = Stage.top()
                return [main, Stage.child("EDIT", text, of: main, ES_MULTILINE)]
            }
            let value = try #require(try read(stage.made[0]).first { $0.value != nil }?.value)
            #expect(value.utf16.count == 99_998 + (edge == "a\u{301}" ? 0 : 1) + kept || value.utf16.count == 99_999 + kept)
            #expect(value.unicodeScalars.allSatisfy { $0.isASCII })
        }
    }

    /// The answer an action gives is asked of the very element, in a moment.
    @Test func anElementSaysThatItChangedAndNeverWhatIsTypedInIt() throws {
        let stage = Stage {
            let main = Stage.top("Antes")
            return [main, Stage.child("BUTTON", "Lembrar", of: main, BS_AUTOCHECKBOX), Stage.child("EDIT", "", of: main)]
        }
        let elements = try read(stage.made[0])
        func held(_ role: String) throws -> UnsafeMutableRawPointer {
            let id = try #require(elements.first { $0.role == role }).id
            return try #require(versailles_uia_hold(id))
        }
        func signs(_ held: UnsafeMutableRawPointer) -> String? {
            guard let text = versailles_uia_signs(held) else { return nil }
            defer { versailles_uia_free(text) }
            return String(cString: text)
        }
        let (window, box, field) = (try held("Window"), try held("CheckBox"), try held("Edit"))
        defer { for one in [window, box, field] { versailles_uia_let_go(one) } }
        let before = [window, box, field].map(signs)
        #expect(before[0]?.contains("Antes") == true)
        #expect([window, box, field].map(signs) == before)

        "Depois".withWide { _ = SetWindowTextW(stage.made[0], $0) }
        SendMessageW(stage.made[1], UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        "nada disto".withWide { text in _ = SendMessageW(stage.made[2], UINT(WM_SETTEXT), 0, LPARAM(Int(bitPattern: text))) }
        #expect(signs(window)?.contains("Depois") == true)
        #expect(signs(box) != before[1])
        #expect(signs(field)?.contains("nada") == false)
        #expect(versailles_uia_hold("42,1,2,3") == nil)
    }
}

/// What a page says of itself, read from what the system answers.
@Suite("What a page says of itself")
struct WindowsPageSignsTests {
    /// It says whether it has loaded, and a page still loading is told apart from one that has loaded.
    @Test func aPageSaysWhetherItIsLoaded() throws {
        let loaded = try #require(HeldElement.signs(from: #"{"gone":false,"loaded":true}"#))
        let loading = try #require(HeldElement.signs(from: #"{"gone":false,"loaded":false}"#))
        #expect(loaded.isLoaded == true && loading.isLoaded == false)
        #expect(loaded.changed(to: loading))
        #expect(HeldElement.signs(from: #"{"gone":false}"#)?.isLoaded == nil)
    }
}

/// What the callback was told, in the order it came.
private final class Heard: @unchecked Sendable {
    let kinds: AsyncStream<Int32>
    private let continuation: AsyncStream<Int32>.Continuation
    init() { (kinds, continuation) = AsyncStream.makeStream() }
    func add(_ kind: Int32) { continuation.yield(kind) }
}

/// A C function pointer cannot be a closure inside `#require`.
private func heardChange(_ kind: Int32, _ pid: Int32, _ runtimeId: UnsafePointer<CChar>?, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<Heard>.fromOpaque(context).takeUnretainedValue().add(kind)
}

@Suite("What a program announces", .timeLimit(.minutes(1)))
struct WindowsAnnouncementTests {
    /// Every button of a dialog, and every menu, counted as a new window: the step then waited all it could.
    @Test func onlyAWindowSomeoneWorksInCountsAsOne() async throws {
        let stage = Stage { [Stage.top("Folha de teste", shown: false), Stage.top(accessory: true, shown: false)] }
        let (main, menu) = (stage.made[0], stage.made[1]), heard = Heard()
        let started = versailles_uia_events_start(Int32(GetCurrentProcessId()), heardChange, Unmanaged.passUnretained(heard).toOpaque())
        let watcher = try #require(started)
        defer { versailles_uia_events_stop(watcher) }
        var told = heard.kinds.makeAsyncIterator()
        func next(_ kind: Int32) async -> [Int32] {
            var before: [Int32] = []
            while let now = await told.next(), now != kind { before.append(now) }
            return before
        }

        ShowWindow(menu, SW_SHOWNOACTIVATE)
        #expect(await !next(0).contains(3))
        ShowWindow(main, SW_SHOWNOACTIVATE)
        #expect(await !next(3).contains(4))
        ShowWindow(menu, SW_HIDE)
        ShowWindow(main, SW_HIDE)
        #expect(await !next(4).contains(3))
    }

    /// Without this the common code never knew that it could stop waiting, nor use what was read while the person spoke.
    @Test func aProgramIsHeardOnlyWhileSomebodyListens() async throws {
        var pid: DWORD = 0
        // The one that is always there on a desktop. Without a desktop there is nothing to hear.
        guard let desktop = GetShellWindow(), GetWindowThreadProcessId(desktop, &pid) != 0 else { return }
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false), app = AppRef(bundleID: nil, name: "shell", pid: Int32(pid))
        #expect(reader.observesChanges(of: app) == false)
        #expect(reader.observationInstallMilliseconds(of: app) == nil)
        let listening = Task { for await _ in reader.changes(for: app) {} }
        while reader.observesChanges(of: app) != true { await Task.yield() }
        #expect(reader.observationInstallMilliseconds(of: app) != nil)
        #expect(reader.observesChanges(of: AppRef(bundleID: nil, name: "other", pid: 4)) == false)
        listening.cancel()
        await listening.value
        #expect(reader.observesChanges(of: app) == false)
    }
}
