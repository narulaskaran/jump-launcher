import AppKit
import Foundation
import JumpCore

@MainActor
final class CoreCommandsModule: JumpModule {
    let id = "core"
    let displayName = "Jump Commands"

    var isEnabled: Bool = true

    private struct Command {
        let localID: String
        let title: String
        let keywords: [String]
        let icon: String
        let shortcutHint: String?
    }

    private enum ActionID {
        static let settings = "settings"
        static let reloadApplications = "reloadApplications"
        static let reloadScripts = "reloadScripts"
        static let quit = "quit"
        static let restart = "restart"
    }

    private let commands: [Command] = [
        Command(
            localID: ActionID.settings,
            title: "Jump Settings",
            keywords: ["settings", "preferences", "prefs"],
            icon: "gearshape",
            shortcutHint: "⌘,"
        ),
        Command(
            localID: ActionID.reloadApplications,
            title: "Reload Applications",
            keywords: ["reload", "rescan", "apps", "applications"],
            icon: "arrow.clockwise",
            shortcutHint: nil
        ),
        Command(
            localID: ActionID.reloadScripts,
            title: "Reload Scripts",
            keywords: ["reload", "rescan", "scripts"],
            icon: "terminal",
            shortcutHint: nil
        ),
        Command(
            localID: ActionID.quit,
            title: "Quit Jump",
            keywords: ["quit", "exit"],
            icon: "power",
            shortcutHint: nil
        ),
        Command(
            localID: ActionID.restart,
            title: "Restart Jump",
            keywords: ["restart", "relaunch"],
            icon: "arrow.triangle.2.circlepath",
            shortcutHint: nil
        ),
    ]

    func start() async {}

    func stop() async {}

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard let settings = commands.first(where: { $0.localID == ActionID.settings }) else { return [] }
            let itemID = "\(id):\(settings.localID)"
            return [
                PaletteItem(
                    id: itemID,
                    moduleID: id,
                    title: settings.title,
                    subtitle: "Theme, accent color, startup, modules",
                    keywords: settings.keywords,
                    icon: .sfSymbol(settings.icon),
                    matchScore: 0,
                    frecencyKey: itemID,
                    primaryActionID: settings.localID,
                    actions: [
                        PaletteActionDescriptor(
                            id: settings.localID,
                            title: settings.title,
                            icon: settings.icon,
                            shortcutHint: settings.shortcutHint
                        )
                    ]
                )
            ]
        }
        return commands.compactMap { command in
            guard let score = FuzzyMatcher.score(
                query: trimmed,
                title: command.title,
                keywords: command.keywords
            ) else {
                return nil
            }
            let itemID = "\(id):\(command.localID)"
            return PaletteItem(
                id: itemID,
                moduleID: id,
                title: command.title,
                keywords: command.keywords,
                icon: .sfSymbol(command.icon),
                matchScore: score,
                frecencyKey: itemID,
                primaryActionID: command.localID,
                actions: [
                    PaletteActionDescriptor(
                        id: command.localID,
                        title: command.title,
                        icon: command.icon,
                        shortcutHint: command.shortcutHint
                    ),
                ]
            )
        }
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        switch actionID {
        case ActionID.settings:
            context.openSettings()
            return .dismiss
        case ActionID.reloadApplications:
            let count = await context.reloadApplications()
            return .toast("Reloaded \(count) apps", .success, dismiss: true)
        case ActionID.reloadScripts:
            let count = await context.reloadScripts()
            return .toast("Reloaded \(count) scripts", .success, dismiss: true)
        case ActionID.quit:
            NSApp.terminate(nil)
            return .none
        case ActionID.restart:
            return await restartJump()
        default:
            return .none
        }
    }

    /// Opens a second instance, then quits this one. `open` is the fallback when Launch Services refuses the bundle URL.
    private func restartJump() async -> ActionOutcome {
        let launched = await launchFreshInstance()
        guard launched else {
            return .toast("Couldn't restart Jump", .error, dismiss: false)
        }
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.terminate(nil)
        return .none
    }

    private func launchFreshInstance() async -> Bool {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = true
            if (try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration)) != nil {
                return true
            }
        }
        let openURL = bundleURL.pathExtension == "app" ? bundleURL : (Bundle.main.executableURL ?? bundleURL)
        let path = openURL.path(percentEncoded: false)
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", path]
            do {
                try process.run()
            } catch {
                return false
            }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
    }
}
