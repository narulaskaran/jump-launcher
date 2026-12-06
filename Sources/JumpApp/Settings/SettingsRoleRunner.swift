import AppKit
import JumpCore
import Observation

@MainActor
final class SettingsRoleRunner: NSObject, NSApplicationDelegate {
    private let preferences = PreferencesStore()
    private let writer = JSONLineIPC.Writer(.standardOutput, label: "com.ksn.jump.settings-role")
    private var state: SnapshotState?
    private var window: SettingsWindowController?
    private lazy var localSigningSummary = ProcessDiagnostics.signingSummary()

    @Observable
    fileprivate final class SnapshotState {
        var snapshot: SettingsSnapshot

        init(_ snapshot: SettingsSnapshot) {
            self.snapshot = snapshot
        }
    }

    static func run(_ app: NSApplication) {
        let runner = SettingsRoleRunner()
        app.setActivationPolicy(.regular)
        app.delegate = runner
        withExtendedLifetime(runner) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PaletteTheme.settingsPreferences = preferences
        HiddenMainMenu.install { [weak self] in self?.window?.show() }
        preferences.onSettingsChange = { [writer] in writer.send(SettingsToParentMessage.preferencesDidChange) }

        let messages = JSONLineIPC.messages(ParentToSettingsMessage.self, from: .standardInput)
        Task {
            for await message in messages {
                switch message {
                case .snapshot(let snapshot): apply(snapshot)
                case .focus: window?.show()
                }
            }
            NSApp.terminate(nil)
        }
        writer.send(SettingsToParentMessage.ready)
    }

    private func apply(_ snapshot: SettingsSnapshot) {
        if let state {
            state.snapshot = snapshot
            return
        }
        let state = SnapshotState(snapshot)
        self.state = state
        let window = SettingsWindowController(preferences: preferences, diagnostics: makeDiagnostics(state))
        self.window = window
        window.show()
    }

    private func makeDiagnostics(_ state: SnapshotState) -> SettingsDiagnostics {
        let writer = writer
        return SettingsDiagnostics(
            hotKeyStatus: {
                state.snapshot.hotKeyRegistered ? .registered : .failed(state.snapshot.hotKeyErrorCode ?? -1)
            },
            spotlightConflict: { state.snapshot.spotlightConflict },
            onTestHotKey: { writer.send(SettingsToParentMessage.testHotKey) },
            onOpenSpotlightSettings: { writer.send(SettingsToParentMessage.openSpotlightSettings) },
            clipboardStatus: {
                SettingsClipboardStatus(
                    pasteboard: state.snapshot.clipboardPasteboardStatus,
                    keychain: state.snapshot.clipboardKeychainStatus
                )
            },
            onResetClipboardKey: { writer.send(SettingsToParentMessage.resetClipboardKey) },
            onClearClipboardHistory: { writer.send(SettingsToParentMessage.clearClipboardHistory) },
            onRetryClipboardKeychain: { writer.send(SettingsToParentMessage.retryClipboardKeychain) },
            skippedScripts: { state.snapshot.skippedScripts },
            onOpenScriptsFolder: { writer.send(SettingsToParentMessage.openScriptsFolder) },
            onReloadScripts: { writer.send(SettingsToParentMessage.reloadScripts) },
            clipboardCount: { state.snapshot.clipboardCount },
            signingSummary: { [weak self] in
                let passed = state.snapshot.signingSummary
                return passed.isEmpty ? (self?.localSigningSummary ?? ProcessDiagnostics.signingSummary()) : passed
            },
            footprintMB: { state.snapshot.footprintMB },
            moduleRows: { state.snapshot.moduleRows },
            onToggleModule: { writer.send(SettingsToParentMessage.toggleModule(id: $0, enabled: $1)) },
            requestSnapshot: { writer.send(SettingsToParentMessage.requestSnapshot) },
            clipboardModuleSettings: {
                let snapshot = state.snapshot
                return ClipboardModuleSettingsView(
                    recordCount: snapshot.clipboardCount,
                    keychainStatus: snapshot.clipboardKeychainStatus,
                    pasteboardStatus: snapshot.clipboardPasteboardStatus,
                    needsKeyRetry: snapshot.clipboardNeedsKeyRetry,
                    needsKeyReset: snapshot.clipboardNeedsKeyReset,
                    databaseRecoveredFromCorruption: snapshot.clipboardRecoveredFromCorruption,
                    retry: { writer.send(SettingsToParentMessage.retryClipboardKeychain) },
                    reset: { writer.send(SettingsToParentMessage.resetClipboardKey) },
                    clear: { writer.send(SettingsToParentMessage.clearClipboardHistory) }
                )
            }
        )
    }
}
