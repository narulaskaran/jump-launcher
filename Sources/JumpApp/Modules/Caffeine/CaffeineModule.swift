import AppKit
import Foundation
import JumpCore
import SwiftUI

/// One root row ("Caffeine"). Return toggles; Tab (or ⌘K → Set Duration…)
/// pushes the hours-entry screen. Never emits per-duration variants.
@MainActor
final class CaffeineModule: JumpModule {
    let id = "caffeine"
    let displayName = "Caffeine"

    var isEnabled: Bool = true

    var onStateChange: (() -> Void)?

    let powerManager = PowerAssertionManager()
    private let statusItem = CaffeineStatusItem()

    enum ActionID {
        static let toggle = "toggle"
        static let configure = "configure"
        static let indefinite = "indefinite"
    }

    static let durationScreenID = "duration"
    static let rootItemID = "caffeine:toggle"

    private static let title = "Caffeine"
    private static let keywords = ["caffeine", "coffee", "awake", "sleep", "display", "keep", "stay"]

    init() {
        powerManager.onStateChange = { [weak self] in
            self?.handlePowerStateChanged()
        }
    }

    func start() async {}

    func stop() async {
        stopSynchronouslyForTermination()
    }

    func stopSynchronouslyForTermination() {
        powerManager.deactivate()
        statusItem.hide()
    }

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let score: Int
        if trimmed.isEmpty {
            score = 0
        } else if let matched = FuzzyMatcher.score(query: trimmed, title: Self.title, keywords: Self.keywords) {
            score = matched
        } else {
            return []
        }
        return [makeRootItem(score: score)]
    }

    private func makeRootItem(score: Int) -> PaletteItem {
        let active = powerManager.isActive
        let timed = active && powerManager.expiresAt != nil

        var actions: [PaletteActionDescriptor] = [
            PaletteActionDescriptor(
                id: ActionID.toggle,
                title: active ? "Turn Off Caffeine" : "Turn On Caffeine",
                icon: active ? "moon.zzz" : "cup.and.saucer.fill",
                shortcutHint: "Return"
            ),
            PaletteActionDescriptor(
                id: ActionID.configure,
                title: "Set Duration…",
                icon: "clock",
                shortcutHint: "Tab"
            ),
        ]
        if timed {
            actions.append(
                PaletteActionDescriptor(id: ActionID.indefinite, title: "Switch to Indefinite", icon: "infinity")
            )
        }

        return PaletteItem(
            id: Self.rootItemID,
            moduleID: id,
            title: Self.title,
            subtitle: active
                ? "Active · Return to turn off · Tab to change duration"
                : "Keep Mac awake · Tab to set duration",
            keywords: Self.keywords,
            icon: .sfSymbol(active ? "cup.and.heat.waves.fill" : "cup.and.saucer.fill"),
            badge: active ? powerManager.formattedRemaining() : nil,
            matchScore: score,
            frecencyKey: Self.rootItemID,
            primaryActionID: ActionID.toggle,
            actions: actions
        )
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        switch actionID {
        case ActionID.toggle:
            if powerManager.isActive {
                powerManager.deactivate()
                return .toast("Caffeine Off", .success, dismiss: true)
            }
            powerManager.activate(duration: nil)
            return powerManager.isActive
                ? .toast("Caffeine On", .success, dismiss: true)
                : .toast("Couldn't keep Mac awake", .error, dismiss: false)
        case ActionID.configure:
            return .push(ModuleRoute(moduleID: id, screenID: Self.durationScreenID))
        case ActionID.indefinite:
            powerManager.activate(duration: nil)
            return .toast("Caffeine On · Indefinite", .success, dismiss: true)
        default:
            return .none
        }
    }

    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)? {
        guard route.screenID == Self.durationScreenID else { return nil }
        return CaffeineDurationScreenController(route: route, powerManager: powerManager)
    }

    private func handlePowerStateChanged() {
        if powerManager.isActive {
            if statusItem.isVisible {
                statusItem.refreshStatusLine()
            } else {
                statusItem.show(
                    manager: powerManager,
                    onExtend: { [weak self] in
                        self?.powerManager.extend(by: 30 * 60)
                    },
                    onTurnOff: { [weak self] in
                        self?.powerManager.deactivate()
                    }
                )
            }
        } else {
            statusItem.hide()
        }
        onStateChange?()
    }
}
