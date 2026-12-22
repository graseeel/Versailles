import AppKit
import SwiftUI
import VersaillesCore
import VersaillesPlatform

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(interactive: Bool = false) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        ignoresMouseEvents = !interactive
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
    }

    func display<Content: View>(_ view: Content, in rect: CGRect) {
        let host = OverlayHost(rootView: view)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: rect.size)
        setFrame(rect, display: false)
        contentView = host
        orderFrontRegardless()
    }

    /// A plain view, for what SwiftUI does not give: the wheel, and a pointer in a panel that is never key.
    func display(_ view: NSView, in rect: CGRect) {
        setFrame(rect, display: false)
        contentView = view
        orderFrontRegardless()
    }

    func shows<Content: View>(_ type: Content.Type) -> Bool { contentView is OverlayHost<Content> }

    func dismiss() {
        orderOut(nil)
        contentView = nil
    }
}

private final class OverlayHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension DobraLayout {
    @MainActor static var current: Self? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return Self(screen: screen.frame, topInset: screen.safeAreaInsets.top,
                    menuHeight: NSStatusBar.system.thickness,
                    left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    }
}

struct TargetMark: View {
    let style: HighlightStyle
    let reduced: Bool
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.reflection.opacity(style == .fill ? 0.23 : 0))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 2))
            .shadow(color: Color(dobra: 0x1162ff), radius: 3)
            .shadow(color: .reflection, radius: 5)
            .padding(8)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .opacity(pulse ? 0.45 : 1)
            .task {
                guard style == .pulse, !reduced else { return }
                withAnimation(.easeInOut(duration: 0.4)) { pulse = true }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                withAnimation(.easeInOut(duration: 0.4)) { pulse = false }
            }
    }
}
