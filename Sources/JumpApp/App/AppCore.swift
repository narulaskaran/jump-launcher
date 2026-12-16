import AppKit
import Foundation
import JumpCore
import os

private let coreLog = Logger(subsystem: "com.ksn.jump", category: "AppCore")

/// Single `@MainActor` composition root owning Jump's stores, modules, palette, and settings.
@MainActor
final class AppCore {
    static let shared = AppCore()

    let preferences = PreferencesStore()
    let hotKeyCenter = HotKeyCenter()
    let registry = ModuleRegistry()
    let iconCache = IconCache.shared
    let hud = HUDWindowController()

    private(set) var database: JumpDatabase?
    private(set) var blobStore: BlobStore?
    private(set) var paletteController: PaletteWindowController?
    private(set) var settingsController: SettingsProcessController?

    private(set) var applicationsModule: ApplicationsModule?
    private(set) var clipboardModule: ClipboardModule?
    private(set) var caffeineModule: CaffeineModule?
    private(set) var scriptsModule: ScriptsModule?
    private(set) var calculatorModule: CalculatorModule?
    private(set) var coreCommandsModule: CoreCommandsModule?

    private var didStart = false

    private init() {}

    func start() {
        guard !didStart else { return }
        didStart = true

        guard AppPaths.isValidBundle else {
            coreLog.fault("Jump launched without a valid CFBundleIdentifier; SwiftData requires a valid bundle.")
            return
        }

        // Register Carbon ⌘Space hotkey synchronously before async work starts.
        if !CommandLine.arguments.contains("--qa-live-palette") && !CommandLine.arguments.contains("--qa-memory") {
            hotKeyCenter.register { [weak self] in
                self?.paletteController?.toggle()
            }
        }

        HiddenMainMenu.install { [weak self] in
            self?.openSettings()
        }

        // Open SwiftData database + BlobStore.
        let storeURL = AppPaths.storeURL
        let blobsDir = AppPaths.blobsDirectory
        let blobStore = BlobStore(blobsDirectory: blobsDir)
        self.blobStore = blobStore

        var recoveredFromCorruption = false
        do {
            let opened = try JumpDatabase.open(storeURL: storeURL)
            self.database = opened.database
            recoveredFromCorruption = opened.recoveredFromCorruption
        } catch {
            coreLog.error("Failed to open JumpDatabase: \(error.localizedDescription, privacy: .public)")
        }

        // Construct and register all compiled-in modules.
        let apps = ApplicationsModule()
        apps.isEnabled = preferences.isModuleEnabled(apps.id)
        self.applicationsModule = apps
        registry.register(apps)

        let messages = MessagesModule()
        messages.isEnabled = preferences.isModuleEnabled(messages.id)
        #if DEBUG
        if CommandLine.arguments.contains("--qa-live-palette") {
            messages.isEnabled = true
            messages.makeSession = MessageFixtures.session
        }
        #endif
        messages.onAvailability = { [weak apps] enabled in
            apps?.shortcuts[MessagesModule.bundleID] = enabled ? .init(
                action: .init(id: "findChat", title: "Find Chat…", icon: "message", shortcutHint: "Tab"),
                route: ModuleRoute(moduleID: "messages", screenID: "picker")
            ) : nil
        }
        registry.register(messages)

        let caffeine = CaffeineModule()
        caffeine.isEnabled = preferences.isModuleEnabled(caffeine.id)
        self.caffeineModule = caffeine
        registry.register(caffeine)

        let scripts = ScriptsModule(preferences: preferences)
        scripts.isEnabled = preferences.isModuleEnabled(scripts.id)
        self.scriptsModule = scripts
        registry.register(scripts)

        if let database {
            let keychain = KeychainKeyStore(service: AppPaths.keychainService)
            let clipboard = ClipboardModule(
                database: database,
                blobStore: blobStore,
                keychain: keychain,
                preferences: preferences,
                iconCache: iconCache
            )
            clipboard.isEnabled = preferences.isModuleEnabled(clipboard.id)
            if recoveredFromCorruption {
                clipboard.markDatabaseRecoveredFromCorruption()
            }
            self.clipboardModule = clipboard
            registry.register(clipboard)
        }

        let calculator = CalculatorModule()
        calculator.isEnabled = preferences.isModuleEnabled(calculator.id)
        self.calculatorModule = calculator
        registry.register(calculator)

        let darkMode = DarkModeModule()
        darkMode.isEnabled = preferences.isModuleEnabled(darkMode.id)
        registry.register(darkMode)

        let coreCommands = CoreCommandsModule()
        coreCommands.isEnabled = true
        self.coreCommandsModule = coreCommands
        registry.register(coreCommands)

        // Wire PaletteWindowController.
        let palette = PaletteWindowController(
            registry: registry,
            state: PaletteState(),
            iconCache: iconCache,
            hud: hud
        )
        palette.internalPasteboardToken = { [weak self] in
            self?.preferences.internalPasteboardToken ?? ""
        }
        palette.onWritePasteboard = { @MainActor payload, token in
            PasteboardMonitor.writeToPasteboard(payload, internalToken: token)
        }
        palette.onWillShow = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let changed = await self.scriptsModule?.refreshIfModified() ?? false
                if changed, self.paletteController?.isVisible == true {
                    self.paletteController?.requestPaletteRefresh()
                }
            }
        }
        palette.onOpenSettings = { [weak self] in
            self?.settingsController?.show()
        }
        palette.onRecordFrecencyUse = { [weak self] key in
            guard let self, let database = self.database else { return }
            Task {
                if let snapshot = try? await database.recordFrecencyUse(key: key, now: Date()) {
                    await MainActor.run {
                        self.paletteController?.state.frecency = snapshot
                    }
                }
            }
        }
        palette.onReloadApplications = { [weak self] in
            guard let apps = self?.applicationsModule else { return 0 }
            return await apps.reloadApps()
        }
        palette.onReloadScripts = { [weak self] in
            guard let scripts = self?.scriptsModule else { return 0 }
            return await scripts.reloadScripts()
        }
        self.paletteController = palette
        // After launch work and the off-main icon prewarm settle, build the
        // expanded palette once off-screen so the first keystroke is warm.
        Task { @MainActor [weak palette] in
            try? await Task.sleep(for: .seconds(4))
            palette?.prewarmRendering()
        }

        // Wire live module update callbacks.
        apps.onAppsUpdated = { [weak palette] in
            palette?.requestPaletteRefresh()
        }
        caffeine.onStateChange = { [weak palette] in
            palette?.requestPaletteRefresh()
        }
        scripts.onScriptsUpdated = { [weak palette] in
            palette?.requestPaletteRefresh()
        }

        self.settingsController = SettingsProcessController(
            snapshot: { Self.shared.makeSettingsSnapshot() },
            handle: { [weak self] message in await self?.handleSettingsMessage(message) }
        )

        // Start enabled modules + load frecency snapshot asynchronously.
        Task { @MainActor in
            if let database, let snapshot = try? await database.loadFrecencySnapshot(now: Date()) {
                palette.state.frecency = snapshot
            }
            await registry.startEnabledModules()

            if recoveredFromCorruption {
                hud.showToast("Recovered from corrupted database; history reset", style: .info)
            } else if hotKeyCenter.spotlightConflictDetected && !preferences.hasDismissedSpotlightBanner {
                hud.showToast("Spotlight also uses ⌘Space — open Settings (⌘,) for setup", style: .info, duration: 3.5)
            }
        }
    }

    func shutdown() async {
        settingsController?.terminateIfRunning()
        hotKeyCenter.unregister()
        await registry.stopAllModules()
    }

    func openSettings() {
        if let paletteController {
            paletteController.openSettings()
        } else {
            settingsController?.show()
        }
    }

    private func makeSettingsSnapshot() -> SettingsSnapshot {
        let errorCode: Int32?
        switch hotKeyCenter.registrationStatus {
        case .registered: errorCode = nil
        case .failed(let code): errorCode = code
        }

        return SettingsSnapshot(
            hotKeyRegistered: errorCode == nil,
            hotKeyErrorCode: errorCode,
            spotlightConflict: hotKeyCenter.checkSpotlightConflict(),
            clipboardPasteboardStatus: clipboardModule?.pasteboardStatusDescription ?? "Unavailable",
            clipboardKeychainStatus: clipboardModule?.keychainStatusDescription ?? "Database unavailable",
            clipboardCount: clipboardModule?.recordCount ?? 0,
            clipboardNeedsKeyRetry: clipboardModule?.needsKeyRetry ?? false,
            clipboardNeedsKeyReset: clipboardModule?.needsKeyReset ?? false,
            clipboardRecoveredFromCorruption: clipboardModule?.databaseRecoveredFromCorruption ?? false,
            skippedScripts: scriptsModule?.skippedDiagnostics ?? [],
            signingSummary: "",
            footprintMB: ProcessDiagnostics.currentPhysicalFootprintMB(),
            moduleRows: registry.modules.filter { $0.id != "core" }.map {
                SettingsModuleRow(id: $0.id, displayName: $0.displayName, isEnabled: $0.isEnabled)
            }
        )
    }

    private func handleSettingsMessage(_ message: SettingsToParentMessage) async {
        switch message {
        case .ready, .requestSnapshot:
            break
        case .preferencesDidChange:
            let oldScriptsPath = preferences.scriptsDirectoryPath
            preferences.reloadFromDefaults()
            if let scriptsModule, scriptsModule.isEnabled, preferences.scriptsDirectoryPath != oldScriptsPath {
                _ = await scriptsModule.reloadScripts()
            }
        case .toggleModule(let id, let enabled):
            guard id != "core", let module = registry.module(for: id), module.isEnabled != enabled else { return }
            preferences.setModuleEnabled(enabled, id: id)
            module.isEnabled = enabled
            if enabled {
                await module.start()
            } else {
                await module.stop()
            }
            paletteController?.requestPaletteRefresh()
        case .testHotKey:
            paletteController?.show()
        case .openSpotlightSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        case .reloadScripts:
            guard let scriptsModule else { return }
            let count = await scriptsModule.reloadScripts()
            hud.showToast("Reloaded \(count) scripts", style: .success)
        case .openScriptsFolder:
            let url = ScriptFolderWatcher.directoryURL(fromPreferences: preferences.scriptsDirectoryPath)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        case .clearClipboardHistory:
            guard let clipboardModule else { return }
            await clipboardModule.clearHistory()
            hud.showToast("Clipboard history cleared", style: .success)
        case .resetClipboardKey:
            guard let clipboardModule else { return }
            await clipboardModule.resetClipboardHistoryAndKey()
            hud.showToast("Clipboard history reset & new key created", style: .success)
        case .retryClipboardKeychain:
            await clipboardModule?.retryKeychainAccess()
        }
    }
}
