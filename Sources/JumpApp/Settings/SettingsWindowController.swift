import AppKit
import SwiftUI

/// Owns the Settings role’s single window.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let preferences: PreferencesStore
    private let diagnostics: SettingsDiagnostics
    private var window: NSWindow?

    init(preferences: PreferencesStore, diagnostics: SettingsDiagnostics) {
        self.preferences = preferences
        self.diagnostics = diagnostics
        super.init()
    }

    func show() {
        if let window {
            window.deminiaturize(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = SettingsView(preferences: preferences, diagnostics: diagnostics)
        let size = NSSize(width: 760, height: 560)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []

        // Full-size content + transparent, hidden title + unified toolbar:
        // the macOS 26 glass sidebar runs up under the traffic lights and the
        // card panes own the whole detail column, like System Settings.
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Jump Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.contentViewController = hosting
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: 720, height: 520)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        position(window)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }

    private func position(_ window: NSWindow) {
        guard let screen = PalettePanel.targetScreenForCurrentCursor()
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else {
            window.center()
            return
        }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        )
        window.setFrameOrigin(origin)
    }
}
