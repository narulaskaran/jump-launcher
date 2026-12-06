import AppKit
import Foundation
import JumpCore
import SwiftUI

struct ScriptRunPayload: Codable, Sendable, Hashable {
    let scriptID: String
    let args: [String]
}

@MainActor
final class ScriptsModule: JumpModule {
    let id = "scripts"
    let displayName = "Scripts"

    var isEnabled: Bool = true

    private(set) var scripts: [ScriptDefinition] = []
    private(set) var skippedDiagnostics: [SkippedScriptDiagnostic] = []
    var onScriptsUpdated: (() -> Void)?

    private let preferences: PreferencesStore
    private let watcher: ScriptFolderWatcher
    private let runner = ScriptRunner()

    private var runningScriptIDs: Set<String> = []
    private var pendingRunArgsByScriptID: [String: [String]] = [:]
    private var scriptsByID: [String: ScriptDefinition] = [:]

    private enum ActionID {
        static let run = "run"
        static let runConfirmed = "runConfirmed"
        static let stop = "stop"
        static let edit = "edit"
        static let reveal = "reveal"
        static let copyPath = "copyPath"
    }

    init(preferences: PreferencesStore) {
        self.preferences = preferences
        let initialDirectory = ScriptFolderWatcher.directoryURL(fromPreferences: preferences.scriptsDirectoryPath)
        self.watcher = ScriptFolderWatcher(initialDirectory: initialDirectory)
        watcher.setScanCompletionHandler { [weak self] result in
            self?.applyScanResult(result)
        }
    }

    func start() async {
        await watcher.ensureDirectoryAndReadme()
        watcher.start()
        _ = await reloadScripts()
    }

    func stop() async {
        watcher.stop()
        await runner.cancelAll()
        runningScriptIDs.removeAll()
    }

    func reloadScripts() async -> Int {
        watcher.updateDirectory(ScriptFolderWatcher.directoryURL(fromPreferences: preferences.scriptsDirectoryPath))
        let result = await watcher.scan()
        applyScanResult(result)
        return result.scripts.count
    }

    func scriptsRootURL() -> URL {
        ScriptFolderWatcher.directoryURL(fromPreferences: preferences.scriptsDirectoryPath)
    }

    @discardableResult
    func refreshIfModified() async -> Bool {
        watcher.updateDirectory(scriptsRootURL())
        return await watcher.refreshIfModified()
    }

    func handlePaletteDidHide() {
        pendingRunArgsByScriptID.removeAll()
    }

    func script(forID scriptID: String) -> ScriptDefinition? {
        scriptsByID[scriptID]
    }

    func decodeRunPayload(_ data: Data?) -> ScriptRunPayload? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(ScriptRunPayload.self, from: data)
    }

    func encodeRunPayload(scriptID: String, args: [String]) -> Data? {
        try? JSONEncoder().encode(ScriptRunPayload(scriptID: scriptID, args: args))
    }

    func encodeScriptIDPayload(_ scriptID: String) -> Data? {
        scriptID.data(using: .utf8)
    }

    func decodeScriptIDPayload(_ data: Data?) -> String? {
        guard let data, let id = String(data: data, encoding: .utf8), !id.isEmpty else { return nil }
        return id
    }

    func runnerHandle() -> ScriptRunner {
        runner
    }

    func setRunning(_ scriptID: String, running: Bool) {
        if running {
            runningScriptIDs.insert(scriptID)
        } else {
            runningScriptIDs.remove(scriptID)
        }
        onScriptsUpdated?()
    }

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return scripts.map { paletteItem(for: $0, matchScore: 0) }
        }

        return scripts.compactMap { script in
            let stem = script.fileURL.deletingPathExtension().lastPathComponent
            var alternates = [stem]
            if let subtitle = script.subtitle {
                alternates.insert(subtitle, at: 0)
            }
            guard let score = FuzzyMatcher.score(
                query: trimmed,
                title: script.title,
                alternateNames: alternates
            ) else {
                return nil
            }
            return paletteItem(for: script, matchScore: score)
        }
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        guard let scriptID = scriptID(fromItemID: itemID),
              let script = scriptsByID[scriptID] else {
            return .none
        }

        switch actionID {
        case ActionID.run:
            return await beginRun(script: script, itemID: itemID, args: [], context: context)
        case ActionID.runConfirmed:
            let args = pendingRunArgsByScriptID.removeValue(forKey: script.id) ?? []
            return await execute(script: script, args: args, context: context)
        case ActionID.stop:
            await runner.cancel(scriptID: script.id)
            setRunning(script.id, running: false)
            return .none
        case ActionID.edit:
            NSWorkspace.shared.open(script.fileURL)
            return .dismiss
        case ActionID.reveal:
            NSWorkspace.shared.activateFileViewerSelecting([script.fileURL])
            return .dismiss
        case ActionID.copyPath:
            context.copyToPasteboard(.text(script.fileURL.path), markInternal: true)
            return .none
        default:
            return .none
        }
    }

    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)? {
        switch route.screenID {
        case "args":
            return ScriptArgumentsScreenController(route: route, module: self)
        case "output":
            return ScriptOutputScreenController(route: route, module: self)
        default:
            return nil
        }
    }

    // MARK: - Run flow

    func beginRun(
        script: ScriptDefinition,
        itemID: String,
        args: [String],
        context: any PaletteContext
    ) async -> ActionOutcome {
        if !script.arguments.isEmpty, args.isEmpty {
            return .push(
                ModuleRoute(
                    moduleID: id,
                    screenID: "args",
                    payload: encodeScriptIDPayload(script.id)
                )
            )
        }

        if script.requiresConfirmation {
            pendingRunArgsByScriptID[script.id] = args
            return .requireConfirmation(
                title: "Run \(script.title)?",
                message: script.subtitle ?? script.fileURL.lastPathComponent,
                confirmLabel: "Run",
                moduleID: id,
                actionID: ActionID.runConfirmed,
                itemID: itemID
            )
        }

        return await execute(script: script, args: args, context: context)
    }

    func execute(script: ScriptDefinition, args: [String], context: any PaletteContext) async -> ActionOutcome {
        context.recordFrecencyUse(key: "scripts:\(script.id)")

        switch script.mode {
        case .view:
            guard let payload = encodeRunPayload(scriptID: script.id, args: args) else {
                return .toast("Could not start script", .error, dismiss: false)
            }
            return .push(ModuleRoute(moduleID: id, screenID: "output", payload: payload))
        case .toast, .silent:
            context.dismiss()
            runInBackground(script: script, args: args, context: context, showToastOnSuccess: script.mode == .toast)
            return .none
        }
    }

    private func runInBackground(
        script: ScriptDefinition,
        args: [String],
        context: any PaletteContext,
        showToastOnSuccess: Bool
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hudToken = UUID()
        setRunning(script.id, running: true)

        Task {
            var hudShown = false
            let hudDelay = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if showToastOnSuccess {
                        context.showPersistentHUD("Running \(script.title)…", token: hudToken)
                        hudShown = true
                    }
                }
            }

            defer {
                hudDelay.cancel()
                if hudShown {
                    context.dismissPersistentHUD(token: hudToken)
                }
                setRunning(script.id, running: false)
            }

            let scriptsRoot = scriptsRootURL()
            do {
                let result = try await runner.run(
                    scriptID: script.id,
                    scriptPath: script.fileURL.path,
                    scriptsRoot: scriptsRoot,
                    args: args,
                    workingDirectory: home,
                    timeout: 30
                )
                let message = lastNonEmptyLineOrStatus(result: result)
                if showToastOnSuccess {
                    let style: ToastStyle = result.exitCode == 0 && !result.wasCancelled && !result.timedOut ? .success : .error
                    context.showToast(message, style: style)
                } else if result.exitCode != 0 || result.timedOut || result.wasCancelled {
                    context.showToast(message, style: .error)
                }
            } catch ScriptRunnerError.alreadyRunning {
                context.showToast("\(script.title) is already running", style: .error)
            } catch {
                context.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    // MARK: - Helpers

    private func applyScanResult(_ result: ScriptScanResult) {
        scripts = result.scripts
        skippedDiagnostics = result.diagnostics
        scriptsByID = Dictionary(uniqueKeysWithValues: result.scripts.map { ($0.id, $0) })
        onScriptsUpdated?()
    }

    private func paletteItem(for script: ScriptDefinition, matchScore: Int) -> PaletteItem {
        let localItemID = script.id
        let itemID = "\(id):\(localItemID)"
        let isRunning = runningScriptIDs.contains(script.id)
        let stem = script.fileURL.deletingPathExtension().lastPathComponent

        var actions: [PaletteActionDescriptor] = [
            PaletteActionDescriptor(id: ActionID.run, title: "Run", shortcutHint: "Return"),
            PaletteActionDescriptor(id: ActionID.edit, title: "Edit in Default Editor"),
            PaletteActionDescriptor(id: ActionID.reveal, title: "Reveal in Finder"),
            PaletteActionDescriptor(id: ActionID.copyPath, title: "Copy Path"),
        ]

        if isRunning {
            actions.insert(
                PaletteActionDescriptor(id: ActionID.stop, title: "Stop Running Script"),
                at: 1
            )
        }

        return PaletteItem(
            id: itemID,
            moduleID: id,
            title: script.title,
            subtitle: script.subtitle,
            keywords: [stem, "script"],
            icon: .sfSymbol(script.iconName),
            badge: isRunning ? "Running" : nil,
            matchScore: matchScore,
            frecencyKey: "scripts:\(script.id)",
            primaryActionID: ActionID.run,
            actions: actions
        )
    }

    private func scriptID(fromItemID itemID: String) -> String? {
        let prefix = "\(id):"
        guard itemID.hasPrefix(prefix) else { return nil }
        return String(itemID.dropFirst(prefix.count))
    }

    private func lastNonEmptyLineOrStatus(result: ScriptExecutionResult) -> String {
        if result.timedOut { return "Timed out" }
        if result.wasCancelled { return "Cancelled" }
        let lines = result.output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return String(last)
        }
        if result.exitCode == 0 {
            return "Done"
        }
        return "Exit \(result.exitCode)"
    }
}