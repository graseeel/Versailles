import CWinNative
import Foundation
import Testing
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

extension HiddenSettings {
    /// As if moved to a screen of that scale, and made as small or as big as asked.
    func size(_ width: Int, _ height: Int, scale: Int) {
        var there = RECT(left: -9000, top: -9000, right: -9000 + LONG(width * scale / 96), bottom: -9000 + LONG(height * scale / 96))
        _ = withUnsafeMutablePointer(to: &there) { SendMessageW(window, UINT(WM_DPICHANGED), WPARAM(scale << 16 | scale), LPARAM(Int(bitPattern: $0))) }
    }

    func place(of control: HWND) -> RECT {
        var r = RECT()
        GetWindowRect(control, &r)
        withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: POINT.self, capacity: 2) { _ = MapWindowPoints(nil, GetParent(control), $0, 2) } }
        return r
    }

    /// How wide the words are in the font of that control.
    func width(of words: String, in control: HWND) -> Int {
        let dc = GetDC(control), size = UnsafeMutablePointer<SIZE>.allocate(capacity: 1)
        defer { ReleaseDC(control, dc); size.deallocate() }
        let old = SelectObject(dc, HGDIOBJ(bitPattern: Int(SendMessageW(control, UINT(WM_GETFONT), 0, 0))))
        defer { SelectObject(dc, old) }
        let units = Array(words.utf16)
        GetTextExtentPoint32W(dc, units, Int32(units.count), size)
        return Int(size.pointee.cx)
    }

    private func choices(of list: HWND) -> [String] {
        (0..<SendMessageW(list, UINT(CB_GETCOUNT), 0, 0)).map { index in
            var text = [WCHAR](repeating: 0, count: 200)
            SendMessageW(list, UINT(CB_GETLBTEXT), WPARAM(index), text.withUnsafeMutableBufferPointer { LPARAM(Int(bitPattern: $0.baseAddress)) })
            return String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
        }
    }

    /// What does not fit on the page that is open.
    func misplaced(scale: Int) -> [String] {
        let px = { $0 * scale / 96 }
        var page = RECT(), wrong: [String] = []
        let kinds = ["STATIC", "BUTTON", "COMBOBOX", "EDIT", "LISTBOX"]
        let all = kinds.flatMap { kind in
            controls(kind).filter { GetWindowLongW($0, GWL_STYLE) & WS_VISIBLE != 0 }.map { control in
                var r = place(of: control)
                if kind == "EDIT" { InflateRect(&r, Int32(px(11)), Int32(px(6))) } // the box drawn around it
                if kind == "LISTBOX" { InflateRect(&r, Int32(px(4)), Int32(px(4))) }
                return (name: "\(kind) \(text(control))", control: control, at: r)
            }
        }
        GetClientRect(GetParent(all[0].control), &page)
        // The names of the sections are drawn in a heavier face than the one the page has.
        for tab in tabs where width(of: text(tab), in: all[0].control) * 108 / 100 + px(8) > Int(place(of: tab).right - place(of: tab).left) {
            wrong.append("\(text(tab)) does not fit the bar")
        }
        for (index, one) in all.enumerated() {
            if Int(one.at.left) < px(20) || Int(one.at.right) > Int(page.right) - px(20) { wrong.append("\(one.name) leaves the page") }
            for other in all[(index + 1)...] {
                var (a, b, both) = (one.at, other.at, RECT())
                if IntersectRect(&both, &a, &b) { wrong.append("\(one.name) is over \(other.name)") }
            }
            if one.name.hasPrefix("STATIC"), Int(one.at.right - one.at.left) < px(150), width(of: text(one.control), in: one.control) > Int(one.at.right - one.at.left) {
                wrong.append("\(one.name) has little room")
            }
            for choice in choices(of: one.control) where one.name.hasPrefix("COMBOBOX") {
                if width(of: choice, in: one.control) > Int(one.at.right - one.at.left) - px(41) { wrong.append("\(choice) does not fit its list") }
            }
        }
        return wrong
    }
}

/// The real pages in the real window.
extension WindowsPillTests {
    /// Someone new, or someone who has everything and whom Windows denies the microphone.
    private func bench(_ language: String, full: Bool) async throws -> (Bench, [SettingsLine]) {
        let transport = MockHTTPTransport()
        let modelsURL = URL(string: "https://api.anthropic.com/v1/models?limit=1000")!
        let payload = Data(#"{"data":[{"id":"claude-haiku-5-5"},{"id":"claude-sonnet-5"},{"id":"claude-opus-5"},{"id":"claude-haiku-4-5"}]}"#.utf8)
        transport.addResponse(HTTPResponse(statusCode: 200, headers: [:], body: payload), for: modelsURL)

        let bench = try Bench(languages: [language], transport: transport) { outside in
            outside.version = full ? "0.0.0" : nil
            outside.microphone = { full ? .denied : .granted }
            outside.computer = {
                full ? HardwareInfo(chip: "Exemplo de processador de nome bem comprido, de 16 núcleos a 3.20GHz", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000,
                                    hasNeuralEngine: false, osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)) : nil
            }
        }
        if full {
            for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
            await bench.settings.show(welcome: false)
            await bench.take(
                "provider.edit:jev\t", "provider.edit.key\tjev-exemplo-1234", "provider.edit.save\t",
                "provider.edit:anthropic\t", "provider.edit.key\tant-exemplo-5678", "provider.edit.test\t"
            )
            await bench.settings.provider.activeTask?.value
            await bench.take("provider.back\t", "speech.enabled\t1", "words\tExemplo, Versailles", "shortcut.record\t3,75")
        }
        await bench.settings.show(welcome: false)
        return (bench, await bench.settings.lines)
    }

    @Test(arguments: ["pt-BR", "en-US"], [false, true]) func everyPageFitsTheSmallestWindow(_ language: String, full: Bool) async throws {
        let (bench, lines) = try await bench(language, full: full)
        defer { bench.end() }
        let settings = HiddenSettings(lines)
        defer { settings.host.stop() }
        for section in SettingsSection.allCases {
            settings.open(lines, section)
            for scale in [96, 120, 144] {
                settings.size(760, 520, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "\(section.rawValue) at \(scale)")
            }
        }
    }

    @Test(arguments: ["pt-BR", "en-US"]) func everythingOnEveryPageHasANameAndIsReachedByTab(_ language: String) async throws {
        let (bench, lines) = try await bench(language, full: true)
        defer { bench.end() }
        let settings = HiddenSettings(lines)
        defer { settings.host.stop() }
        for section in SettingsSection.allCases {
            settings.open(lines, section)
            let read = try settings.read().filter { line in ["RadioButton", "ComboBox", "Edit", "CheckBox", "Button", "List"].contains { line.hasPrefix("\($0) | ") } }
            // The arrow of a list is a button of Windows, with the same name in every list.
            let alike = read.count - Set(read).count, arrows = max(0, settings.controls("COMBOBOX").count - 1)
            #expect(!read.contains { $0.contains(" | ?") } && alike == arrows, "\(section.rawValue): \(read)")

            var reached: Set<HWND> = [], stop = GetNextDlgTabItem(settings.window, nil, false)
            while let here = stop, reached.insert(here).inserted { stop = GetNextDlgTabItem(settings.window, here, false) }
            // Of a group of options, Tab goes to the chosen one and the arrows to the others.
            let expected = ["BUTTON", "COMBOBOX", "EDIT", "LISTBOX"].flatMap(settings.controls).filter { IsWindowEnabled($0) }.filter { control in
                let isOption = GetWindowLongW(control, GWL_STYLE) & BS_TYPEMASK == BS_AUTORADIOBUTTON
                return !isOption || SendMessageW(control, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
            }
            #expect(!expected.isEmpty)
            #expect(Set(expected).isSubset(of: reached) && reached.count == expected.count + 1, "\(section.rawValue), and its name in the bar")
        }
    }

    @Test(arguments: ["pt-BR", "en-US"]) func providerEditorsAndModelSearchFitAndAreAccessible(_ language: String) async throws {
        let (bench, _) = try await bench(language, full: true)
        defer { bench.end() }

        // Jev editor (paid test + key page link).
        await bench.take("provider.edit:jev\t")
        let jevLines = await bench.settings.lines
        // Anthropic editor with model search open.
        await bench.take("provider.back\t", "provider.edit:anthropic\t", "provider.edit.models\t")
        await bench.settings.provider.activeTask?.value
        let searchLines = await bench.settings.lines
        #expect(searchLines.contains { if case .search("provider.edit.modelSearch", _, _, _, _, _, _) = $0 { true } else { false } })
        // Add provider chooser.
        await bench.take("provider.back\t", "provider.add\t")
        let addLines = await bench.settings.lines

        let settings = HiddenSettings(jevLines, .providers)
        defer { settings.host.stop() }
        for (name, lines) in [("jev", jevLines), ("search", searchLines), ("add", addLines)] {
            settings.open(lines, .providers)
            for scale in [96, 120, 144] {
                settings.size(760, 520, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "\(name) at \(scale)")
            }
            let read = try settings.read().filter { line in ["RadioButton", "ComboBox", "Edit", "CheckBox", "Button", "List"].contains { line.hasPrefix("\($0) | ") } }
            let alike = read.count - Set(read).count, arrows = max(0, settings.controls("COMBOBOX").count - 1)
            #expect(!read.contains { $0.contains(" | ?") } && alike == arrows, "\(name): \(read)")
        }
    }

    /// The pages as they look, for the eye and for a pull request. `VERSAILLES_SETTINGS_PICTURES=<folder>`, and only this test: the theme is
    /// of the whole program.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func pictures(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (light, full, scales) in [(true, true, [96]), (false, true, [96]), (true, false, [96]), (false, false, [96])] {
            let (bench, lines) = try await bench(language, full: full)
            defer { bench.end() }
            try withWindows(light: light) {
                let settings = HiddenSettings(lines)
                defer { settings.host.stop() }
                for scale in scales {
                    settings.size(860, 740, scale: scale)
                    settings.open(lines, .providers)
                    let theme = light ? "light" : "dark"
                    let state = full ? "full" : "new"
                    let name = [language, theme, state, "\(scale * 100 / 96)", "providers"].joined(separator: "-")
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(name + ".png"))
                }
            }
            if full {
                await bench.take("provider.edit:jev\t")
                let jevLines = await bench.settings.lines
                await bench.take("provider.back\t", "provider.edit:anthropic\t", "provider.edit.models\t")
                await bench.settings.provider.activeTask?.value
                let searchLines = await bench.settings.lines
                try withWindows(light: light) {
                    let settings = HiddenSettings(jevLines, .providers)
                    defer { settings.host.stop() }
                    let theme = light ? "light" : "dark"
                    settings.size(860, 740, scale: 96)
                    settings.open(jevLines, .providers)
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent("\(language)-\(theme)-100-providers-jev.png"))
                    settings.open(searchLines, .providers)
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent("\(language)-\(theme)-100-providers-search.png"))
                }
            }
        }
    }

    /// The decision-key card and the Claude subscription editor, for the eye in both languages and themes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfTheDecisionCardAndClaudeEditor(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let card = try Bench(languages: [language])
        defer { card.end() }
        await card.settings.show(welcome: false)
        let cardLines = await card.settings.lines
        let claude = try Bench(languages: [language], saved: [.claudeCodeSubscription()]) {
            $0.claudeState = { .notSignedIn }
        }
        defer { claude.end() }
        await claude.settings.show(welcome: false)
        await claude.take("provider.edit:claude-code\t")
        let editorLines = await claude.settings.lines

        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(cardLines, .providers)
                defer { settings.host.stop() }
                settings.size(860, 740, scale: 96)
                for (name, lines) in [("decision-card", cardLines), ("claude-editor", editorLines)] {
                    settings.open(lines, .providers)
                    #expect(settings.misplaced(scale: 96) == [], "\(name), \(language), \(light)")
                    let theme = light ? "light" : "dark"
                    let file = "\(language)-\(theme)-\(name).png"
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }

    /// Windows in that theme, for this program alone: another registry of the person, which goes away.
    func withWindows(light: Bool, _ body: () throws -> Void) throws {
        let name = wideString("Software\\VersaillesTests-\(UUID().uuidString)")
        // HKEY_CURRENT_USER as C has it: Swift's lacks the sign, and this one call wants it.
        let ofThePerson = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
        var person: HKEY?, colors: HKEY?, value: DWORD = light ? 1 : 0
        #expect(RegCreateKeyExW(HKEY_CURRENT_USER, name, 0, nil, DWORD(REG_OPTION_VOLATILE), REGSAM(MAXIMUM_ALLOWED), nil, &person, nil) == ERROR_SUCCESS)
        #expect(RegCreateKeyExW(person, wideString("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), 0, nil, DWORD(REG_OPTION_VOLATILE),
                                REGSAM(MAXIMUM_ALLOWED), nil, &colors, nil) == ERROR_SUCCESS)
        _ = withUnsafeBytes(of: &value) { RegSetValueExW(colors, wideString("AppsUseLightTheme"), 0, DWORD(REG_DWORD), $0.bindMemory(to: BYTE.self).baseAddress, 4) }
        RegCloseKey(colors)
        #expect(RegOverridePredefKey(ofThePerson, person) == ERROR_SUCCESS)
        defer {
            RegOverridePredefKey(ofThePerson, nil)
            RegCloseKey(person)
            RegDeleteTreeW(HKEY_CURRENT_USER, name)
        }
        try body()
    }

    func picture(of window: HWND) throws -> Data {
        var r = RECT()
        GetWindowRect(window, &r)
        let (width, height) = (r.right - r.left, r.bottom - r.top)
        let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, width, height)
        defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
        RedrawWindow(window, nil, nil, UINT(RDW_UPDATENOW | RDW_ALLCHILDREN))
        let old = SelectObject(dc, bitmap)
        // Black, which no page has, until Windows puts together the frame with what was painted.
        for frame in 0..<100 where frame < 2 || GetPixel(dc, width / 2, height / 2) == 0 {
            DwmFlush()
            PrintWindow(window, dc, UINT(PW_RENDERFULLCONTENT))
        }
        SelectObject(dc, old)
        var info = BITMAPINFO(), pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
        info.bmiHeader = BITMAPINFOHEADER(biSize: DWORD(MemoryLayout<BITMAPINFOHEADER>.size), biWidth: width, biHeight: -height, biPlanes: 1, biBitCount: 32,
                                          biCompression: DWORD(BI_RGB), biSizeImage: 0, biXPelsPerMeter: 0, biYPelsPerMeter: 0, biClrUsed: 0, biClrImportant: 0)
        #expect(GetDIBits(dc, bitmap, 0, UINT(height), &pixels, &info, UINT(DIB_RGB_COLORS)) == height)
        for at in stride(from: 0, to: pixels.count, by: 4) { (pixels[at], pixels[at + 2], pixels[at + 3]) = (pixels[at + 2], pixels[at], 255) }
        var bytes: UnsafeMutablePointer<UInt8>?, count = 0
        #expect(versailles_win_encode_image(pixels, width, height, 0, 0, &bytes, &count) == 0)
        defer { versailles_win_free(bytes) }
        return Data(bytes: try #require(bytes), count: count)
    }
}
