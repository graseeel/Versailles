import Foundation
import WinSDK

/// Windows of this process, out of the screen, on a thread of their own that answers for them.
final class Stage: @unchecked Sendable {
    private(set) var made: [HWND] = []

    init(_ make: @escaping @Sendable () -> [HWND?]) {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            registerStageClass()
            made = make().compactMap { $0 }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
        }
        ready.wait()
    }

    deinit { for window in made { PostMessageW(window, UINT(WM_CLOSE), 0, 0) } }
}

/// A real window, not a STATIC: UI Automation tells a STATIC as text, and then nothing inside it is read.
fileprivate func registerStageClass() {
    "VersaillesStage".withWide { name in
        var kind = WNDCLASSW()
        kind.lpszClassName = name
        kind.hInstance = GetModuleHandleW(nil)
        kind.lpfnWndProc = { window, message, wide, long in
            if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
            // The keys are for what is in it.
            if message == UINT(WM_SETFOCUS), let inside = GetWindow(window, UINT(GW_CHILD)) { SetFocus(inside) }
            return DefWindowProcW(window, message, wide, long)
        }
        RegisterClassW(&kind)
    }
}

extension Stage {
    /// `accessory`: as a menu is made, which nobody works in.
    static func top(_ title: String = "", accessory: Bool = false, shown: Bool = true, owner: HWND? = nil) -> HWND? {
        let style = accessory ? DWORD(WS_POPUP) : DWORD(WS_OVERLAPPEDWINDOW)
        let window = title.withWide { title in
            "VersaillesStage".withWide {
                CreateWindowExW(accessory ? DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE) : 0, $0, title, style, -9000, -9000, 300, 200,
                                owner, nil, GetModuleHandleW(nil), nil)
            }
        }
        if shown { ShowWindow(window, SW_SHOWNOACTIVATE) }
        return window
    }

    static func child(_ kind: String, _ text: String, of parent: HWND?, _ style: Int32 = 0) -> HWND? {
        let window = kind.withWide {
            CreateWindowExW(0, $0, nil, DWORD(WS_CHILD | WS_VISIBLE | style), 0, 0, 120, 40, parent, nil, GetModuleHandleW(nil), nil)
        }
        guard let window else { return nil }
        // An EDIT keeps only some tens of thousands of letters unless it is told otherwise, before the text is put in.
        if kind == "EDIT" { _ = SendMessageW(window, UINT(EM_SETLIMITTEXT), 0, 0) }
        text.withWide { _ = SetWindowTextW(window, $0) }
        return window
    }
}

extension String {
    func withWide<T>(_ body: (UnsafePointer<WCHAR>) -> T) -> T { withCString(encodedAs: UTF16.self, body) }
}
