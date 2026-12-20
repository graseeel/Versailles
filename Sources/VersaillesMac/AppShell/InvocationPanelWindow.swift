import AppKit
import SwiftUI

@MainActor
public final class InvocationPanelWindow {
    private let panel: InvocationKeyPanel
    private var previousApp: NSRunningApplication?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var onKey: (() -> Void)?
    private var onCancel: (() -> Void)?

    public init(model: InvocationPanelModel) {
        panel = InvocationKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: 290),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: InvocationPanel(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    public func show(onKey: @escaping () -> Void, onCancel: @escaping () -> Void) {
        guard !panel.isVisible else { return }
        self.onKey = onKey
        self.onCancel = onCancel
        previousApp = NSWorkspace.shared.frontmostApplication
        if let layout = DobraLayout.current {
            panel.setFrame(layout.panelFrame(width: 510, height: 290), display: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.onCancel?() }
        }
    }

    public func hide() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        panel.orderOut(nil)
        previousApp?.activate(options: [])
        previousApp = nil
        onKey = nil
        onCancel = nil
    }

    var isKeyForTesting: Bool { panel.isKeyWindow }
    var hasMonitorsForTesting: Bool { localMonitor != nil || globalMonitor != nil }

    private func handle(_ event: NSEvent) -> Bool {
        guard panel.isKeyWindow else { return false }
        if event.keyCode == 53 {
            onCancel?()
            return true
        }
        onKey?()
        return false
    }
}

private final class InvocationKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
